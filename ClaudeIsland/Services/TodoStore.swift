//
//  TodoStore.swift
//  VibeNotchMulti
//
//  Local JSON-backed store for personal project todos inside the Dynamic Island
//

import Combine
import Foundation
import SwiftUI

private struct TodoUndoSnapshot {
    let items: [PersonalTodoItem]
    let actionLabel: String
    let wasCompletion: Bool
    let coalesceKey: String?
    let createdAt: Date
}

private struct PendingCompletionEntry {
    let token: UUID
    let label: String
    let cancel: () -> Void
}

@MainActor
final class TodoStore: ObservableObject {
    static let shared = TodoStore()

    @Published private(set) var items: [PersonalTodoItem] = []
    @Published private(set) var customProjects: [String] = []
    @Published private(set) var canUndo: Bool = false
    @Published private(set) var canRedo: Bool = false
    @Published private(set) var undoNotice: String? = nil

    private let storageURL: URL
    private let backupURL: URL
    private let projectsURL: URL
    private let enableSideEffects: Bool
    private let ioQueue = DispatchQueue(label: "com.vibenotch.todostore.io", qos: .utility)

    private var undoStack: [TodoUndoSnapshot] = []
    private var redoStack: [TodoUndoSnapshot] = []
    private var pendingCompletions: [PendingCompletionEntry] = []
    private var undoNoticeToken: Int = 0
    private let maxUndoDepth = 50
    private var debouncedSaveWork: DispatchWorkItem?
    private var hasPendingDebouncedSave: Bool = false

    init(storageDirectory: URL? = nil, enableSideEffects: Bool = true) {
        let dir = storageDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vibe-notch-multi", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("todos.json")
        self.backupURL = dir.appendingPathComponent("todos.json.bak")
        self.projectsURL = dir.appendingPathComponent("projects.json")
        self.enableSideEffects = enableSideEffects
        load()
    }

    // MARK: - Undo / Redo & Pending Celebration Cancellation

    @discardableResult
    func registerPendingCompletion(label: String, cancel: @escaping () -> Void) -> UUID {
        let token = UUID()
        pendingCompletions.append(PendingCompletionEntry(token: token, label: label, cancel: cancel))
        updateUndoFlags()
        return token
    }

    func unregisterPendingCompletion(_ token: UUID) {
        pendingCompletions.removeAll { $0.token == token }
        updateUndoFlags()
    }

    private func recordUndo(label: String, wasCompletion: Bool = false, coalesceKey: String? = nil) {
        if let coalesceKey,
           let last = undoStack.last,
           last.coalesceKey == coalesceKey,
           Date().timeIntervalSince(last.createdAt) < 2.5 {
            return
        }
        undoStack.append(
            TodoUndoSnapshot(
                items: items,
                actionLabel: label,
                wasCompletion: wasCompletion,
                coalesceKey: coalesceKey,
                createdAt: Date()
            )
        )
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst(undoStack.count - maxUndoDepth)
        }
        redoStack.removeAll()
        updateUndoFlags()
    }

    private func updateUndoFlags() {
        canUndo = !pendingCompletions.isEmpty || !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    private func showUndoNotice(_ text: String) {
        undoNoticeToken += 1
        let token = undoNoticeToken
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            undoNotice = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.undoNoticeToken == token else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.undoNotice = nil
            }
        }
    }

    /// Undoes either an in-flight completion celebration (0..1.05s) OR the latest committed Todo mutation.
    /// Whenever a task completion is undone, immediately stops the 10s trackpad vibration & dismisses celebration visuals!
    @discardableResult
    func undo() -> Bool {
        if let pending = pendingCompletions.popLast() {
            pending.cancel()
            if enableSideEffects {
                TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: true)
                TaskHaptics.uncheck()
            }
            updateUndoFlags()
            showUndoNotice("↩ 已撤回：\(pending.label)")
            return true
        }

        guard let prev = undoStack.popLast() else { return false }
        redoStack.append(
            TodoUndoSnapshot(
                items: items,
                actionLabel: prev.actionLabel,
                wasCompletion: prev.wasCompletion,
                coalesceKey: prev.coalesceKey,
                createdAt: Date()
            )
        )
        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
            items = prev.items
        }
        save()

        if enableSideEffects {
            if prev.wasCompletion {
                TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: true)
            }
            TaskHaptics.uncheck()
        }
        updateUndoFlags()
        showUndoNotice("↩ 已撤回：\(prev.actionLabel)")
        return true
    }

    @discardableResult
    func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(
            TodoUndoSnapshot(
                items: items,
                actionLabel: next.actionLabel,
                wasCompletion: next.wasCompletion,
                coalesceKey: next.coalesceKey,
                createdAt: Date()
            )
        )
        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
            items = next.items
        }
        save()
        if enableSideEffects {
            TaskHaptics.toggleFold()
        }
        updateUndoFlags()
        showUndoNotice("↪ 已重做：\(next.actionLabel)")
        return true
    }

    /// Preserves user's manual drag-and-drop order (with pinned items floating gently to top)
    var pendingItems: [PersonalTodoItem] {
        let active = items.filter { !$0.isCompleted }
        let pinned = active.filter(\.isPinned)
        let normal = active.filter { !$0.isPinned }
        return pinned + normal
    }

    var completedItems: [PersonalTodoItem] {
        items
            .filter { $0.isCompleted }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
    }

    var pendingCount: Int {
        items.filter { !$0.isCompleted }.count
    }

    func allProjectNames(including sessionProjects: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let ignored = Set(["antigravity", "agy cli", "codex", "claude code", "python", "cpp", "web"])
        for name in customProjects + items.map(\.projectName) + sessionProjects {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.contains("]("),
                  !trimmed.contains("file:"),
                  !ignored.contains(trimmed.lowercased()) else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    func addCustomProject(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !customProjects.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            customProjects.insert(trimmed, at: 0)
            saveProjects()
        }
    }

    /// Supports `@ProjectName task title` shorthand or explicit project name, with optional initial linked steps
    @discardableResult
    func add(
        rawTitle: String,
        defaultProject: String,
        projectPath: String? = nil,
        notes: String = "",
        sourceHarness: AgentHarness? = nil,
        initialSubtasks: [PersonalSubtask] = []
    ) -> PersonalTodoItem? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var project = defaultProject
        var title = trimmed

        if trimmed.hasPrefix("@") {
            let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2 {
                project = String(parts[0].dropFirst())
                title = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !title.isEmpty else { return nil }

        let item = PersonalTodoItem(
            projectName: project,
            projectPath: projectPath,
            title: title,
            notes: notes,
            sourceHarness: sourceHarness,
            subtasks: initialSubtasks
        )
        recordUndo(label: "新建任务")
        items.insert(item, at: 0)
        save()
        return item
    }

    func promoteFromSession(_ session: SessionState) {
        let summaryText: String
        if let pending = session.pendingToolName {
            let detail = session.pendingToolInput.map { ": \($0)" } ?? ""
            summaryText = "确认 \(pending)\(detail)"
        } else if let msg = session.lastMessage, !msg.isEmpty {
            summaryText = "跟进：\(String(msg.prefix(90)))"
        } else {
            summaryText = "跟进 \(session.displayTitle)"
        }
        _ = add(
            rawTitle: summaryText,
            defaultProject: session.projectName,
            projectPath: session.cwd.isEmpty ? nil : session.cwd,
            notes: "来自 \(session.harness.displayName) · \(session.displayTitle)",
            sourceHarness: session.harness
        )
    }

    /// 最上面的卡片顶行即「标题」：只有标题本身完成时，整张标题卡片才进入「已完成」（内部主任务/小任务仅在卡片内打勾，绝不篡改标题或拆散归档！）
    func toggleCompleted(_ item: PersonalTodoItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let willComplete = !items[idx].isCompleted
        recordUndo(label: willComplete ? "完成标题" : "取消完成", wasCompletion: willComplete)
        items[idx].isCompleted.toggle()
        items[idx].completedAt = items[idx].isCompleted ? Date() : nil
        if enableSideEffects {
            if willComplete {
                TaskReminderManager.shared.dismissAllAlerts(forItemId: item.id)
            } else {
                TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: false)
            }
        }
        save()
    }

    // MARK: - Scheduled Task Reminders

    func setReminder(for item: PersonalTodoItem, at date: Date?) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        guard items[idx].reminderAt != date || items[idx].reminderFired else { return }
        recordUndo(label: date == nil ? "清除提醒" : "设置提醒")
        items[idx].reminderAt = date
        items[idx].reminderFired = false
        if enableSideEffects {
            TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: nil)
            if date != nil {
                TaskReminderManager.shared.ensureNotificationAuthorization()
            }
        }
        save()
    }

    func setSubtaskReminder(in item: PersonalTodoItem, subtaskId: String, at date: Date?) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        guard items[idx].subtasks[sIdx].reminderAt != date || items[idx].subtasks[sIdx].reminderFired else { return }
        recordUndo(label: date == nil ? "清除子任务提醒" : "设置子任务提醒")
        items[idx].subtasks[sIdx].reminderAt = date
        items[idx].subtasks[sIdx].reminderFired = false
        if enableSideEffects {
            TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: subtaskId)
            if date != nil {
                TaskReminderManager.shared.ensureNotificationAuthorization()
            }
        }
        save()
    }

    func markReminderFired(itemId: String, subtaskId: String?) {
        guard let idx = items.firstIndex(where: { $0.id == itemId }) else { return }
        if let subtaskId {
            guard let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
            guard !items[idx].subtasks[sIdx].reminderFired else { return }
            items[idx].subtasks[sIdx].reminderFired = true
        } else {
            guard !items[idx].reminderFired else { return }
            items[idx].reminderFired = true
        }
        save()
    }

    func snoozeReminder(itemId: String, subtaskId: String?, minutes: Int) {
        let nextDate = Date().addingTimeInterval(Double(max(1, minutes)) * 60.0)
        guard let idx = items.firstIndex(where: { $0.id == itemId }) else { return }
        if let subtaskId {
            guard let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
            items[idx].subtasks[sIdx].reminderAt = nextDate
            items[idx].subtasks[sIdx].reminderFired = false
        } else {
            items[idx].reminderAt = nextDate
            items[idx].reminderFired = false
        }
        if enableSideEffects {
            TaskReminderManager.shared.dismissAlert(itemId: itemId, subtaskId: subtaskId)
        }
        save()
    }

    func completeByIds(itemId: String, subtaskId: String?) {
        guard let item = items.first(where: { $0.id == itemId }) else { return }
        if let subtaskId {
            if let sub = item.subtasks.first(where: { $0.id == subtaskId }), !sub.isCompleted {
                toggleSubtask(in: item, subtaskId: subtaskId)
            }
        } else if !item.isCompleted {
            toggleCompleted(item)
        }
    }

    func togglePinned(_ item: PersonalTodoItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        recordUndo(label: items[idx].isPinned ? "取消置顶" : "置顶任务")
        items[idx].isPinned.toggle()
        save()
    }

    func updateHarness(_ item: PersonalTodoItem, harness: AgentHarness?) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              items[idx].sourceHarness != harness else { return }
        recordUndo(label: "修改工具")
        items[idx].sourceHarness = harness
        save()
    }

    func updateProject(_ item: PersonalTodoItem, projectName: String, projectPath: String?) {
        let trimmed = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        guard items[idx].projectName != trimmed || items[idx].projectPath != projectPath else { return }
        recordUndo(label: "移动项目")
        items[idx].projectName = trimmed
        items[idx].projectPath = projectPath
        save()
    }

    func updateTitle(_ item: PersonalTodoItem, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        if items[idx].title != trimmed {
            recordUndo(label: "修改标题")
            items[idx].title = trimmed
            save()
        }
    }

    func updateNotes(_ item: PersonalTodoItem, notes: String) {
        let normalized = notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : notes
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        if items[idx].notes != normalized {
            recordUndo(label: "修改本行备注", coalesceKey: "topic:\(item.id)")
            items[idx].notes = normalized
            scheduleDebouncedSave()
        }
    }

    func updateItem(
        _ item: PersonalTodoItem,
        projectName: String,
        projectPath: String?,
        title: String,
        notes: String,
        harness: AgentHarness?
    ) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        recordUndo(label: "编辑任务")
        items[idx].projectName = trimmedProject.isEmpty ? items[idx].projectName : trimmedProject
        items[idx].projectPath = projectPath
        items[idx].title = trimmedTitle
        items[idx].notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        items[idx].sourceHarness = harness
        save()
    }

    // MARK: - Reorder Main Tasks (Drag & Drop, including cross-project move)

    func reorderMainItem(fromId: String, toId: String) {
        guard fromId != toId,
              let fromIdx = items.firstIndex(where: { $0.id == fromId }),
              let toIdx = items.firstIndex(where: { $0.id == toId }) else { return }
        recordUndo(label: "拖动排序")
        var moved = items.remove(at: fromIdx)
        let target = items[toIdx > fromIdx ? toIdx - 1 : toIdx]
        if moved.projectName.caseInsensitiveCompare(target.projectName) != .orderedSame {
            moved.projectName = target.projectName
            moved.projectPath = target.projectPath
        }
        if moved.isPinned != target.isPinned {
            moved.isPinned = target.isPinned
        }
        items.insert(moved, at: toIdx)
        save()
    }

    /// Places `fromId` directly before or after `targetId`, adopting target's project & pin state.
    /// Used by static insertion-line drag reorder so the drop position matches the blue indicator line 1:1.
    func reorderMainItem(fromId: String, relativeToId targetId: String, insertAfter: Bool) {
        guard fromId != targetId,
              let fromIdx = items.firstIndex(where: { $0.id == fromId }),
              items.contains(where: { $0.id == targetId }) else { return }
        recordUndo(label: "拖动排序")
        var moved = items.remove(at: fromIdx)
        guard let targetIdx = items.firstIndex(where: { $0.id == targetId }) else {
            items.insert(moved, at: fromIdx)
            return
        }
        let target = items[targetIdx]
        if moved.projectName.caseInsensitiveCompare(target.projectName) != .orderedSame {
            moved.projectName = target.projectName
            moved.projectPath = target.projectPath
        }
        if moved.isPinned != target.isPinned {
            moved.isPinned = target.isPinned
        }
        let insertIdx = insertAfter ? (targetIdx + 1) : targetIdx
        items.insert(moved, at: insertIdx)
        save()
    }

    func moveMainItem(fromId: String, toProjectName: String, projectPath: String?, atTop: Bool = false) {
        guard let fromIdx = items.firstIndex(where: { $0.id == fromId }) else { return }
        let needsProjectChange = items[fromIdx].projectName.caseInsensitiveCompare(toProjectName) != .orderedSame
        let needsMoveTop = atTop && fromIdx != 0
        guard needsProjectChange || needsMoveTop else { return }
        recordUndo(label: "移动项目")
        if needsProjectChange {
            items[fromIdx].projectName = toProjectName
            items[fromIdx].projectPath = projectPath
        }
        if needsMoveTop {
            let moved = items.remove(at: fromIdx)
            items.insert(moved, at: 0)
        }
        save()
    }

    // MARK: - 3-Tier Hierarchy: 标题 -> 题目下的主任务 (level 0, 默认放最后) -> 串/并行小任务 (level >= 1, 自动缩进)

    private func subtreeEndIndex(at startIdx: Int, in steps: [PersonalSubtask]) -> Int {
        guard startIdx >= 0 && startIdx < steps.count else { return startIdx }
        let baseLevel = steps[startIdx].indentLevel
        var end = startIdx
        while end + 1 < steps.count && steps[end + 1].indentLevel > baseLevel {
            end += 1
        }
        return end
    }

    /// 标题下添加主任务：默认排在当前标题所有任务的最后一个（`indentLevel = 0`，不带串/并行标签）
    @discardableResult
    func addMainTasksUnderTitle(
        to item: PersonalTodoItem,
        titles: [String],
        harness: AgentHarness? = nil,
        afterMainStepId: String? = nil,
        shouldRecordUndo: Bool = true
    ) -> String? {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return nil }
        let newSteps: [PersonalSubtask] = titles.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return PersonalSubtask(
                title: trimmed,
                isCompleted: false,
                harness: harness,
                relation: .parallel,
                indentLevel: 0
            )
        }
        guard !newSteps.isEmpty else { return nil }

        let insertPos: Int
        if let sibId = afterMainStepId,
           let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == sibId }) {
            insertPos = subtreeEndIndex(at: sIdx, in: items[idx].subtasks) + 1
        } else {
            insertPos = items[idx].subtasks.count
        }

        if shouldRecordUndo {
            recordUndo(label: "添加主任务")
        }
        items[idx].subtasks.insert(contentsOf: newSteps, at: insertPos)
        save()
        return newSteps.last?.id
    }

    /// 主任务或任意子任务下添加「并行 / 串行」小任务：自动缩进（`parent.indentLevel + 1`），排在该父任务子树末尾！
    @discardableResult
    func addIndentedChildSubtasks(
        to item: PersonalTodoItem,
        parentStepId: String?,
        afterSiblingStepId: String? = nil,
        explicitLevel: Int? = nil,
        drafts: [ParsedSubstepDraft],
        harness: AgentHarness? = nil,
        shouldRecordUndo: Bool = true
    ) -> String? {
        guard !drafts.isEmpty, let idx = items.firstIndex(where: { $0.id == item.id }) else { return nil }
        let steps = items[idx].subtasks

        let insertPos: Int
        let childLevel: Int
        if let sibId = afterSiblingStepId,
           let sibIdx = steps.firstIndex(where: { $0.id == sibId }) {
            childLevel = max(1, min(explicitLevel ?? steps[sibIdx].indentLevel, PersonalSubtask.maxIndentLevel))
            insertPos = subtreeEndIndex(at: sibIdx, in: steps) + 1
        } else if let pId = parentStepId,
                  let pIdx = steps.firstIndex(where: { $0.id == pId }) {
            let parentLevel = steps[pIdx].indentLevel
            childLevel = min(parentLevel + 1, PersonalSubtask.maxIndentLevel)
            insertPos = subtreeEndIndex(at: pIdx, in: steps) + 1
        } else {
            childLevel = max(1, min(explicitLevel ?? 1, PersonalSubtask.maxIndentLevel))
            insertPos = steps.count
        }

        let newSteps: [PersonalSubtask] = drafts.compactMap { draft in
            let trimmed = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return PersonalSubtask(
                title: trimmed,
                isCompleted: false,
                harness: harness,
                relation: draft.relation,
                indentLevel: childLevel
            )
        }
        guard !newSteps.isEmpty else { return nil }

        if shouldRecordUndo {
            recordUndo(label: "添加子任务")
        }
        items[idx].subtasks.insert(contentsOf: newSteps, at: insertPos)
        save()
        return newSteps.last?.id
    }

    func splitMainItem(_ item: PersonalTodoItem, using plan: ParsedTaskPlan) {
        guard plan.isMultiStep, let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        recordUndo(label: "智能拆分")
        items[idx].title = plan.mainTitle
        _ = addMainTasksUnderTitle(
            to: items[idx],
            titles: plan.steps.map(\.title),
            harness: nil,
            afterMainStepId: nil,
            shouldRecordUndo: false
        )
    }

    func setSubtaskRelation(in item: PersonalTodoItem, subtaskId: String, relation: StepRelation) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        let wasMainTask = items[idx].subtasks[sIdx].indentLevel == 0
        guard items[idx].subtasks[sIdx].relation != relation || wasMainTask else { return }
        recordUndo(label: relation == .serial ? "设为串行小任务" : "设为并行小任务")
        items[idx].subtasks[sIdx].relation = relation
        if wasMainTask {
            // Turning a level-0 task into serial/parallel auto-indents it under the preceding task!
            let prevLevel = (sIdx == 0) ? 0 : items[idx].subtasks[sIdx - 1].indentLevel
            items[idx].subtasks[sIdx].indentLevel = max(1, min(prevLevel + 1, PersonalSubtask.maxIndentLevel))
        }
        save()
    }

    func toggleSubtaskRelation(in item: PersonalTodoItem, subtaskId: String) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        let nextRelation: StepRelation = (items[idx].subtasks[sIdx].relation == .serial) ? .parallel : .serial
        setSubtaskRelation(in: item, subtaskId: subtaskId, relation: nextRelation)
    }

    /// Indents (`delta > 0`) or outdents (`delta < 0`) a task (along with its entire subtree!).
    func adjustSubtaskIndent(in item: PersonalTodoItem, subtaskId: String, delta: Int, preferredRelation: StepRelation? = nil) {
        guard delta != 0 else { return }
        moveSubtaskSubtree(
            in: item,
            subtaskId: subtaskId,
            beforeOrAfterTargetId: nil,
            moveDownPastTarget: false,
            indentDelta: delta,
            relationOverride: preferredRelation
        )
    }

    // MARK: - Tree Ownership & Subtree Drag Operations

    /// Drops Task Y onto Task X inside the same 标题卡片 -> auto-indents Y (`X.indentLevel + 1`) at the end of X's children as ∥并行 or ↳串行!
    func nestSubtaskUnderParent(
        in item: PersonalTodoItem,
        draggedStepId: String,
        targetParentStepId: String,
        relation: StepRelation
    ) {
        guard draggedStepId != targetParentStepId,
              let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == draggedStepId }),
              let initialTargetIdx = items[idx].subtasks.firstIndex(where: { $0.id == targetParentStepId }) else { return }

        let endIdx = subtreeEndIndex(at: sIdx, in: items[idx].subtasks)
        // Prevent nesting a parent task inside one of its own descendants
        guard !(initialTargetIdx >= sIdx && initialTargetIdx <= endIdx) else { return }

        recordUndo(label: "缩进为下级子任务")

        let extracted = Array(items[idx].subtasks[sIdx...endIdx])
        let baseOldLevel = extracted[0].indentLevel
        items[idx].subtasks.removeSubrange(sIdx...endIdx)

        guard let newParentIdx = items[idx].subtasks.firstIndex(where: { $0.id == targetParentStepId }) else {
            items[idx].subtasks.insert(contentsOf: extracted, at: min(sIdx, items[idx].subtasks.count))
            return
        }

        let parentLevel = items[idx].subtasks[newParentIdx].indentLevel
        let newHeadLevel = min(parentLevel + 1, PersonalSubtask.maxIndentLevel)
        let insertPos = subtreeEndIndex(at: newParentIdx, in: items[idx].subtasks) + 1

        let shifted = extracted.enumerated().map { offset, sub -> PersonalSubtask in
            var copy = sub
            if offset == 0 {
                copy.indentLevel = newHeadLevel
                copy.relation = relation
            } else {
                let relDepth = max(1, sub.indentLevel - baseOldLevel)
                copy.indentLevel = min(newHeadLevel + relDepth, PersonalSubtask.maxIndentLevel)
            }
            return copy
        }

        items[idx].subtasks.insert(contentsOf: shifted, at: insertPos)
        save()
    }

    /// Reorders a task (along with its entire subtree) vertically and/or adjusts its indentation level cleanly.
    func moveSubtaskSubtree(
        in item: PersonalTodoItem,
        subtaskId: String,
        beforeOrAfterTargetId: String?,
        moveDownPastTarget: Bool = false,
        indentDelta: Int = 0,
        relationOverride: StepRelation? = nil
    ) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }

        let endIdx = subtreeEndIndex(at: sIdx, in: items[idx].subtasks)
        let extracted = Array(items[idx].subtasks[sIdx...endIdx])
        let baseOldLevel = extracted[0].indentLevel

        if let targetId = beforeOrAfterTargetId,
           let tIdx = items[idx].subtasks.firstIndex(where: { $0.id == targetId }),
           tIdx >= sIdx && tIdx <= endIdx {
            // Target is inside our own subtree -> ignore vertical move
            if indentDelta == 0 && relationOverride == nil { return }
        }

        var working = items[idx].subtasks
        working.removeSubrange(sIdx...endIdx)

        let insertAt: Int
        if let targetId = beforeOrAfterTargetId,
           targetId != subtaskId,
           let tIdx = working.firstIndex(where: { $0.id == targetId }) {
            if moveDownPastTarget {
                insertAt = subtreeEndIndex(at: tIdx, in: working) + 1
            } else {
                insertAt = tIdx
            }
        } else if indentDelta < 0 {
            // Outdenting in-place: place right after former parent's remaining children so siblings stay under former parent!
            var pos = min(sIdx, working.count)
            while pos < working.count && working[pos].indentLevel >= baseOldLevel {
                pos += 1
            }
            insertAt = pos
        } else {
            insertAt = min(sIdx, working.count)
        }

        let maxAllowedLevel: Int
        if insertAt == 0 {
            maxAllowedLevel = baseOldLevel >= 1 && indentDelta >= 0 ? 1 : 0
        } else {
            maxAllowedLevel = min(working[insertAt - 1].indentLevel + 1, PersonalSubtask.maxIndentLevel)
        }
        let desiredLevel = max(0, baseOldLevel + indentDelta)
        let newHeadLevel = min(desiredLevel, maxAllowedLevel)

        let didMovePosition = (insertAt != sIdx)
        let didChangeLevel = (newHeadLevel != baseOldLevel)
        let nextRel = relationOverride ?? extracted[0].relation
        let didChangeRel = (nextRel != extracted[0].relation)
        guard didMovePosition || didChangeLevel || didChangeRel else { return }

        let undoLabel: String
        if didChangeLevel {
            undoLabel = newHeadLevel == 0 ? "设为主任务" : "调整缩进层级"
        } else if didMovePosition {
            undoLabel = "排序任务"
        } else {
            undoLabel = "切换串并行"
        }
        recordUndo(label: undoLabel)

        let shifted = extracted.enumerated().map { offset, sub -> PersonalSubtask in
            var copy = sub
            if offset == 0 {
                copy.indentLevel = newHeadLevel
                copy.relation = nextRel
            } else {
                let relDepth = max(1, sub.indentLevel - baseOldLevel)
                copy.indentLevel = min(newHeadLevel + relDepth, PersonalSubtask.maxIndentLevel)
            }
            return copy
        }

        working.insert(contentsOf: shifted, at: insertAt)
        items[idx].subtasks = working
        save()
    }

    /// Combines an entire 标题卡片 into another 标题卡片:
    /// By default (`asSubtaskRelation == nil`), appends at the bottom as a 主任务 (`indentLevel = 0`) and shifts its children by +1!
    func nestMainItem(_ draggedId: String, into targetId: String, asSubtaskRelation: StepRelation? = nil) {
        guard draggedId != targetId,
              let fromIdx = items.firstIndex(where: { $0.id == draggedId }),
              items.contains(where: { $0.id == targetId }) else { return }

        recordUndo(label: asSubtaskRelation == nil ? "归入标题为任务" : "归入为子任务")
        let dragged = items.remove(at: fromIdx)
        guard let targetIdx = items.firstIndex(where: { $0.id == targetId }) else {
            items.insert(dragged, at: fromIdx)
            return
        }

        let headLevel: Int
        let headRelation: StepRelation
        if let rel = asSubtaskRelation {
            // Attach under the last task of target card (auto-indented), or at level 1 if target has no tasks yet
            if let lastMainIdx = items[targetIdx].subtasks.lastIndex(where: { $0.indentLevel == 0 }) {
                headLevel = min(items[targetIdx].subtasks[lastMainIdx].indentLevel + 1, PersonalSubtask.maxIndentLevel)
            } else {
                headLevel = 1
            }
            headRelation = rel
        } else {
            headLevel = 0
            headRelation = .parallel
        }

        let convertedMain = PersonalSubtask(
            title: dragged.title,
            notes: dragged.notes,
            isCompleted: dragged.isCompleted,
            harness: dragged.sourceHarness == items[targetIdx].sourceHarness ? nil : dragged.sourceHarness,
            relation: headRelation,
            indentLevel: headLevel,
            reminderAt: dragged.reminderAt,
            reminderFired: dragged.reminderFired
        )

        let childShift = headLevel + 1
        let shiftedChildren = dragged.subtasks.map { child -> PersonalSubtask in
            var copy = child
            copy.indentLevel = min(child.indentLevel + childShift, PersonalSubtask.maxIndentLevel)
            return copy
        }

        items[targetIdx].subtasks.append(convertedMain)
        items[targetIdx].subtasks.append(contentsOf: shiftedChildren)
        save()
    }

    /// Moves a task (and its subtree) from one 标题卡片 into another 标题卡片 (appended at end as 主任务 by default).
    func moveSubtask(
        _ stepId: String,
        from sourceTodoId: String,
        to targetTodoId: String
    ) {
        guard sourceTodoId != targetTodoId,
              let srcIdx = items.firstIndex(where: { $0.id == sourceTodoId }),
              let dstIdx = items.firstIndex(where: { $0.id == targetTodoId }),
              let sIdx = items[srcIdx].subtasks.firstIndex(where: { $0.id == stepId }) else { return }

        recordUndo(label: "移入其他标题")
        let endIdx = subtreeEndIndex(at: sIdx, in: items[srcIdx].subtasks)
        let extracted = Array(items[srcIdx].subtasks[sIdx...endIdx])
        let baseLevel = extracted[0].indentLevel
        items[srcIdx].subtasks.removeSubrange(sIdx...endIdx)

        let normalized = extracted.enumerated().map { offset, sub -> PersonalSubtask in
            var copy = sub
            if offset == 0 {
                copy.indentLevel = 0
            } else {
                let relDepth = max(1, sub.indentLevel - baseLevel)
                copy.indentLevel = min(relDepth, PersonalSubtask.maxIndentLevel)
            }
            return copy
        }
        items[dstIdx].subtasks.append(contentsOf: normalized)
        save()
    }

    /// Detaches a task (along with its indented subtree) into its own standalone top-level 标题卡片.
    func detachSubtaskToMain(
        _ stepId: String,
        from sourceTodoId: String,
        toProjectName: String? = nil,
        projectPath: String? = nil
    ) {
        guard let srcIdx = items.firstIndex(where: { $0.id == sourceTodoId }),
              let sIdx = items[srcIdx].subtasks.firstIndex(where: { $0.id == stepId }) else { return }

        recordUndo(label: "独立为新标题")
        let source = items[srcIdx]
        let endIdx = subtreeEndIndex(at: sIdx, in: source.subtasks)
        let extracted = Array(items[srcIdx].subtasks[sIdx...endIdx])
        items[srcIdx].subtasks.removeSubrange(sIdx...endIdx)

        guard let head = extracted.first else { return }
        let baseLevel = head.indentLevel
        let children = extracted.dropFirst().map { sub -> PersonalSubtask in
            var copy = sub
            // Direct children of `head` become level 0 主任务 if they didn't have deeper children, or keep relative depth cleanly:
            // wait — if `head` was a 主任务 (level 0), its level-1 串/并行小任务 stay level 1 if kept, OR become level 0 主任务 under the new 标题!
            // Shift by (baseLevel + 1) so direct children of the newly promoted 标题 become 主任务 (level 0) and grandchildren stay level >= 1 小任务!
            copy.indentLevel = max(0, min(sub.indentLevel - (baseLevel + 1), PersonalSubtask.maxIndentLevel))
            return copy
        }

        let newCard = PersonalTodoItem(
            projectName: toProjectName ?? source.projectName,
            projectPath: toProjectName != nil ? projectPath : source.projectPath,
            title: head.title,
            notes: head.notes,
            sourceHarness: head.harness ?? source.sourceHarness,
            isPinned: source.isPinned && toProjectName == nil,
            isCompleted: head.isCompleted,
            subtasks: children,
            reminderAt: head.reminderAt,
            reminderFired: head.reminderFired
        )
        let insertAt = (toProjectName != nil && toProjectName?.caseInsensitiveCompare(source.projectName) != .orderedSame)
            ? 0
            : min(srcIdx + 1, items.count)
        items.insert(newCard, at: insertAt)
        save()
    }

    func toggleSubtask(in item: PersonalTodoItem, subtaskId: String) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }

        let willComplete = !items[idx].subtasks[sIdx].isCompleted
        recordUndo(label: willComplete ? "完成任务" : "取消完成", wasCompletion: willComplete)
        items[idx].subtasks[sIdx].isCompleted.toggle()
        if enableSideEffects {
            if willComplete {
                TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: subtaskId)
            } else {
                TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: false)
            }
        }
        save()
    }

    func updateSubtaskTitle(in item: PersonalTodoItem, subtaskId: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }),
              items[idx].subtasks[sIdx].title != trimmed else { return }
        recordUndo(label: "修改任务")
        items[idx].subtasks[sIdx].title = trimmed
        save()
    }

    func updateSubtaskNotes(in item: PersonalTodoItem, subtaskId: String, notes: String) {
        let normalized = notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : notes
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }),
              items[idx].subtasks[sIdx].notes != normalized else { return }
        recordUndo(label: "修改本行备注", coalesceKey: "step:\(item.id):\(subtaskId)")
        items[idx].subtasks[sIdx].notes = normalized
        scheduleDebouncedSave()
    }

    func updateSubtaskHarness(in item: PersonalTodoItem, subtaskId: String, harness: AgentHarness?) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }),
              items[idx].subtasks[sIdx].harness != harness else { return }
        recordUndo(label: "修改工具")
        items[idx].subtasks[sIdx].harness = harness
        save()
    }

    func deleteSubtask(in item: PersonalTodoItem, subtaskId: String) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        recordUndo(label: "删除任务")
        let removedLevel = items[idx].subtasks[sIdx].indentLevel
        items[idx].subtasks.remove(at: sIdx)
        if enableSideEffects {
            TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: subtaskId)
        }

        // Pull directly nested deeper children left by 1 level so no orphan indentation gap remains
        var k = sIdx
        while k < items[idx].subtasks.count && items[idx].subtasks[k].indentLevel > removedLevel {
            items[idx].subtasks[k].indentLevel = max(0, items[idx].subtasks[k].indentLevel - 1)
            k += 1
        }
        save()
    }

    func moveSubtask(in item: PersonalTodoItem, subtaskId: String, offset: Int) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        let target = sIdx + offset
        guard target >= 0 && target < items[idx].subtasks.count else { return }
        let targetId = items[idx].subtasks[target].id
        moveSubtaskSubtree(
            in: item,
            subtaskId: subtaskId,
            beforeOrAfterTargetId: targetId,
            moveDownPastTarget: offset > 0
        )
    }

    func delete(_ item: PersonalTodoItem) {
        guard items.contains(where: { $0.id == item.id }) else { return }
        recordUndo(label: "删除任务")
        items.removeAll { $0.id == item.id }
        if enableSideEffects {
            TaskReminderManager.shared.dismissAllAlerts(forItemId: item.id)
        }
        save()
    }

    func clearCompleted() {
        guard items.contains(where: \.isCompleted) else { return }
        recordUndo(label: "清空已完成")
        items.removeAll { $0.isCompleted }
        save()
    }

    /// Immediately triggers any pending debounced note save asynchronously.
    func flushPendingSave() {
        guard hasPendingDebouncedSave else { return }
        debouncedSaveWork?.cancel()
        debouncedSaveWork = nil
        hasPendingDebouncedSave = false
        save()
    }

    /// Synchronously drains all queued disk writes (called on app termination & in tests).
    func flushSync() {
        flushPendingSave()
        ioQueue.sync {}
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: storageURL), !data.isEmpty {
            if let decoded = try? decoder.decode([PersonalTodoItem].self, from: data) {
                self.items = decoded
            } else {
                // Primary todos.json is corrupted: preserve forensic copy & auto-recover from rolling .bak!
                let stamp = Int(Date().timeIntervalSince1970)
                let quarantineURL = storageURL.deletingLastPathComponent()
                    .appendingPathComponent("todos.json.corrupt-\(stamp)")
                try? data.write(to: quarantineURL, options: .atomic)

                if let bakData = try? Data(contentsOf: backupURL),
                   let recovered = try? decoder.decode([PersonalTodoItem].self, from: bakData) {
                    self.items = recovered
                }
            }
        } else if let bakData = try? Data(contentsOf: backupURL),
                  let recovered = try? decoder.decode([PersonalTodoItem].self, from: bakData) {
            self.items = recovered
        }

        if let pData = try? Data(contentsOf: projectsURL),
           let decodedProjects = try? JSONDecoder().decode([String].self, from: pData) {
            self.customProjects = decodedProjects
        }
    }

    private func scheduleDebouncedSave(delay: TimeInterval = 0.35) {
        debouncedSaveWork?.cancel()
        hasPendingDebouncedSave = true
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debouncedSaveWork = nil
            self.hasPendingDebouncedSave = false
            self.save()
        }
        debouncedSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func save() {
        debouncedSaveWork?.cancel()
        debouncedSaveWork = nil
        hasPendingDebouncedSave = false

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(items) else { return }
        let url = storageURL
        let bak = backupURL
        ioQueue.async {
            // Preserve previous known-good todos.json in rolling .bak before atomic swap
            if let existing = try? Data(contentsOf: url), !existing.isEmpty {
                try? existing.write(to: bak, options: .atomic)
            }
            try? data.write(to: url, options: .atomic)
        }
    }

    private func saveProjects() {
        guard let data = try? JSONEncoder().encode(customProjects) else { return }
        let url = projectsURL
        ioQueue.async {
            try? data.write(to: url, options: .atomic)
        }
    }
}
