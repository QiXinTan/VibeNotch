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
    private let projectsURL: URL
    private let ioQueue = DispatchQueue(label: "com.vibenotch.todostore.io", qos: .utility)

    private var undoStack: [TodoUndoSnapshot] = []
    private var redoStack: [TodoUndoSnapshot] = []
    private var pendingCompletions: [PendingCompletionEntry] = []
    private var undoNoticeToken: Int = 0
    private let maxUndoDepth = 50

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vibe-notch-multi", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("todos.json")
        self.projectsURL = dir.appendingPathComponent("projects.json")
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

    private func recordUndo(label: String, wasCompletion: Bool = false, coalesceNotes: Bool = false) {
        if coalesceNotes,
           let last = undoStack.last,
           last.actionLabel == label,
           Date().timeIntervalSince(last.createdAt) < 2.5 {
            return
        }
        undoStack.append(
            TodoUndoSnapshot(
                items: items,
                actionLabel: label,
                wasCompletion: wasCompletion,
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
            TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: true)
            TaskHaptics.uncheck()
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
                createdAt: Date()
            )
        )
        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
            items = prev.items
        }
        save()

        if prev.wasCompletion {
            TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: true)
        }
        TaskHaptics.uncheck()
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
                createdAt: Date()
            )
        )
        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
            items = next.items
        }
        save()
        TaskHaptics.toggleFold()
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

    func toggleCompleted(_ item: PersonalTodoItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let willComplete = !items[idx].isCompleted

        // If completing an active main task (gray circle) that STILL has ANY uncompleted task in the thread
        // (whether serial child OR parallel sibling!):
        // archive ONLY the finished main task and promote the first uncompleted task up to become the new main task!
        if willComplete,
           let nextIdx = items[idx].subtasks.firstIndex(where: { !$0.isCompleted }) {
            recordUndo(label: "完成任务", wasCompletion: true)
            let now = Date()
            let finishedMain = items[idx]
            let nextStep = finishedMain.subtasks[nextIdx]
            let promotedLevel = nextStep.indentLevel

            let archivedStep = PersonalTodoItem(
                projectName: finishedMain.projectName,
                projectPath: finishedMain.projectPath,
                title: finishedMain.title,
                notes: "",
                sourceHarness: finishedMain.sourceHarness,
                isPinned: false,
                isCompleted: true,
                subtasks: [],
                createdAt: finishedMain.createdAt,
                completedAt: now
            )

            items[idx].title = nextStep.title
            items[idx].reminderAt = nextStep.reminderAt
            items[idx].reminderFired = nextStep.reminderFired
            if let stepHarness = nextStep.harness {
                items[idx].sourceHarness = stepHarness
            }
            items[idx].subtasks.remove(at: nextIdx)

            // If promoted task was indented (serial child at level >= 1), shift its contiguous continuation left by 1 level.
            // If promoted task was parallel at level 0, keep its level-1 children at level 1
            // right beneath the new main task and keep remaining level-0 parallel siblings at level 0!
            if promotedLevel >= 1 {
                var k = nextIdx
                while k < items[idx].subtasks.count && items[idx].subtasks[k].indentLevel >= promotedLevel {
                    items[idx].subtasks[k].indentLevel = max(0, items[idx].subtasks[k].indentLevel - 1)
                    let prevLevel = (k == 0) ? 0 : items[idx].subtasks[k - 1].indentLevel
                    items[idx].subtasks[k].relation = (items[idx].subtasks[k].indentLevel > prevLevel) ? .serial : .parallel
                    k += 1
                }
            }

            items.append(archivedStep)
            TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: nil)
            save()
            return
        }

        recordUndo(label: willComplete ? "完成任务" : "取消完成", wasCompletion: willComplete)
        items[idx].isCompleted.toggle()
        items[idx].completedAt = items[idx].isCompleted ? Date() : nil
        if willComplete {
            TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: nil)
        } else {
            TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: false)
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
        TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: nil)
        if date != nil {
            TaskReminderManager.shared.ensureNotificationAuthorization()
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
        TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: subtaskId)
        if date != nil {
            TaskReminderManager.shared.ensureNotificationAuthorization()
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
        TaskReminderManager.shared.dismissAlert(itemId: itemId, subtaskId: subtaskId)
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
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        if items[idx].notes != trimmed {
            recordUndo(label: "修改备注", coalesceNotes: true)
            items[idx].notes = trimmed
            save()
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

    // MARK: - Linked Steps (Insert Serial / Parallel After ANY Task)

    @discardableResult
    func addSubtask(
        to item: PersonalTodoItem,
        title: String,
        harness: AgentHarness? = nil,
        relation: StepRelation = .serial,
        afterStepId: String? = nil,
        insertAtTop: Bool = false
    ) -> String? {
        return addSubtasks(
            to: item,
            drafts: [ParsedSubstepDraft(title: title, relation: relation)],
            harness: harness,
            afterStepId: afterStepId,
            insertAtTop: insertAtTop
        )
    }

    @discardableResult
    func addSubtasks(
        to item: PersonalTodoItem,
        drafts: [ParsedSubstepDraft],
        harness: AgentHarness? = nil,
        afterStepId: String? = nil,
        insertAtTop: Bool = false,
        shouldRecordUndo: Bool = true
    ) -> String? {
        guard !drafts.isEmpty, let idx = items.firstIndex(where: { $0.id == item.id }) else { return nil }

        let insertPos: Int
        let anchorLevel: Int
        if let stepId = afterStepId,
           let aIdx = items[idx].subtasks.firstIndex(where: { $0.id == stepId }) {
            insertPos = aIdx + 1
            anchorLevel = items[idx].subtasks[aIdx].indentLevel
        } else if insertAtTop {
            insertPos = 0
            anchorLevel = 0
        } else {
            insertPos = items[idx].subtasks.count
            anchorLevel = items[idx].subtasks.last?.indentLevel ?? 0
        }

        var currentLevel = anchorLevel
        var serialStepsInserted = 0
        var newSteps: [PersonalSubtask] = []

        for draft in drafts {
            let trimmed = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if draft.relation == .serial {
                currentLevel = min(currentLevel + 1, 4)
                serialStepsInserted += 1
            }
            newSteps.append(
                PersonalSubtask(
                    title: trimmed,
                    isCompleted: false,
                    harness: harness,
                    relation: draft.relation,
                    indentLevel: currentLevel
                )
            )
        }
        guard !newSteps.isEmpty else { return nil }

        if shouldRecordUndo {
            recordUndo(label: "添加子任务")
        }

        // If serial step(s) were inserted mid-list, shift only the contiguous deeper continuation right
        if serialStepsInserted > 0 && insertPos < items[idx].subtasks.count {
            var k = insertPos
            while k < items[idx].subtasks.count && items[idx].subtasks[k].indentLevel > anchorLevel {
                items[idx].subtasks[k].indentLevel = min(items[idx].subtasks[k].indentLevel + serialStepsInserted, 4)
                k += 1
            }
        }

        items[idx].subtasks.insert(contentsOf: newSteps, at: insertPos)
        save()
        return newSteps.last?.id
    }

    func splitMainItem(_ item: PersonalTodoItem, using plan: ParsedTaskPlan) {
        guard plan.isMultiStep, let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        recordUndo(label: "智能拆分")
        items[idx].title = plan.mainTitle
        _ = addSubtasks(to: items[idx], drafts: plan.steps, harness: nil, afterStepId: nil, insertAtTop: true, shouldRecordUndo: false)
    }

    func toggleSubtaskRelation(in item: PersonalTodoItem, subtaskId: String) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        let prevLevel = (sIdx == 0) ? 0 : items[idx].subtasks[sIdx - 1].indentLevel
        let oldLevel = items[idx].subtasks[sIdx].indentLevel
        let delta: Int
        if oldLevel > prevLevel {
            delta = prevLevel - oldLevel
        } else {
            delta = min(prevLevel + 1, 4) - oldLevel
        }
        guard delta != 0 else { return }
        adjustSubtaskIndent(in: item, subtaskId: subtaskId, delta: delta)
    }

    func adjustSubtaskIndent(in item: PersonalTodoItem, subtaskId: String, delta: Int) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        let prevLevel = (sIdx == 0) ? 0 : items[idx].subtasks[sIdx - 1].indentLevel
        let maxLevel = min(prevLevel + 1, 4)
        let oldLevel = items[idx].subtasks[sIdx].indentLevel
        let nextLevel = max(0, min(oldLevel + delta, maxLevel))
        let appliedDelta = nextLevel - oldLevel
        guard appliedDelta != 0 else { return }

        recordUndo(label: "调整层级")
        items[idx].subtasks[sIdx].indentLevel = nextLevel
        items[idx].subtasks[sIdx].relation = (nextLevel > prevLevel) ? .serial : .parallel

        // Carry this step's entire folder subtree along with the indentation change (Python block semantics)
        var k = sIdx + 1
        while k < items[idx].subtasks.count && items[idx].subtasks[k].indentLevel > oldLevel {
            let shifted = max(0, min(items[idx].subtasks[k].indentLevel + appliedDelta, 4))
            items[idx].subtasks[k].indentLevel = shifted
            let pLevel = items[idx].subtasks[k - 1].indentLevel
            items[idx].subtasks[k].relation = (shifted > pLevel) ? .serial : .parallel
            k += 1
        }
        save()
    }

    // MARK: - Folder-Tree Ownership Transfers (Nest / Move Subtree / Detach to Main)

    /// Nests an entire task thread card inside another task thread card (changing ownership like dragging into a folder).
    func nestMainItem(_ draggedId: String, into targetId: String) {
        guard draggedId != targetId,
              let fromIdx = items.firstIndex(where: { $0.id == draggedId }),
              items.contains(where: { $0.id == targetId }) else { return }

        recordUndo(label: "归入子任务")
        let dragged = items.remove(at: fromIdx)
        guard let targetIdx = items.firstIndex(where: { $0.id == targetId }) else {
            items.insert(dragged, at: fromIdx)
            return
        }

        let convertedMain = PersonalSubtask(
            title: dragged.title,
            isCompleted: dragged.isCompleted,
            harness: dragged.sourceHarness == items[targetIdx].sourceHarness ? nil : dragged.sourceHarness,
            relation: .serial,
            indentLevel: 1,
            reminderAt: dragged.reminderAt,
            reminderFired: dragged.reminderFired
        )
        let shiftedChildren = dragged.subtasks.map { child -> PersonalSubtask in
            var copy = child
            copy.indentLevel = min(child.indentLevel + 1, 4)
            return copy
        }

        items[targetIdx].subtasks.append(convertedMain)
        items[targetIdx].subtasks.append(contentsOf: shiftedChildren)

        if !dragged.notes.isEmpty {
            if items[targetIdx].notes.isEmpty {
                items[targetIdx].notes = dragged.notes
            } else {
                items[targetIdx].notes += " | " + dragged.notes
            }
        }
        save()
    }

    /// Moves a subtask (along with its contiguous indented subtree) into another task thread card.
    func moveSubtask(_ stepId: String, from sourceTodoId: String, to targetTodoId: String) {
        guard sourceTodoId != targetTodoId,
              let srcIdx = items.firstIndex(where: { $0.id == sourceTodoId }),
              let dstIdx = items.firstIndex(where: { $0.id == targetTodoId }),
              let sIdx = items[srcIdx].subtasks.firstIndex(where: { $0.id == stepId }) else { return }

        recordUndo(label: "移动子任务")
        let baseLevel = items[srcIdx].subtasks[sIdx].indentLevel
        var endIdx = sIdx
        while endIdx + 1 < items[srcIdx].subtasks.count && items[srcIdx].subtasks[endIdx + 1].indentLevel > baseLevel {
            endIdx += 1
        }

        let extracted = Array(items[srcIdx].subtasks[sIdx...endIdx])
        items[srcIdx].subtasks.removeSubrange(sIdx...endIdx)

        let normalized = extracted.enumerated().map { offset, sub -> PersonalSubtask in
            var copy = sub
            let relDepth = max(0, sub.indentLevel - baseLevel)
            copy.indentLevel = min(1 + relDepth, 4)
            copy.relation = (offset == 0 || relDepth > 0) ? .serial : .parallel
            return copy
        }
        items[dstIdx].subtasks.append(contentsOf: normalized)
        save()
    }

    /// Detaches a subtask (along with its indented subtree) into its own standalone top-level task thread card.
    func detachSubtaskToMain(
        _ stepId: String,
        from sourceTodoId: String,
        toProjectName: String? = nil,
        projectPath: String? = nil
    ) {
        guard let srcIdx = items.firstIndex(where: { $0.id == sourceTodoId }),
              let sIdx = items[srcIdx].subtasks.firstIndex(where: { $0.id == stepId }) else { return }

        recordUndo(label: "独立为主任务")
        let source = items[srcIdx]
        let baseLevel = source.subtasks[sIdx].indentLevel
        var endIdx = sIdx
        while endIdx + 1 < source.subtasks.count && source.subtasks[endIdx + 1].indentLevel > baseLevel {
            endIdx += 1
        }

        let extracted = Array(items[srcIdx].subtasks[sIdx...endIdx])
        items[srcIdx].subtasks.removeSubrange(sIdx...endIdx)

        guard let head = extracted.first else { return }
        let children = extracted.dropFirst().map { sub -> PersonalSubtask in
            var copy = sub
            copy.indentLevel = max(0, min(sub.indentLevel - baseLevel, 4))
            return copy
        }

        let newCard = PersonalTodoItem(
            projectName: toProjectName ?? source.projectName,
            projectPath: toProjectName != nil ? projectPath : source.projectPath,
            title: head.title,
            notes: "",
            sourceHarness: head.harness ?? source.sourceHarness,
            isPinned: false,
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

    func reorderSubtask(in item: PersonalTodoItem, fromId: String, toId: String) {
        guard fromId != toId,
              let idx = items.firstIndex(where: { $0.id == item.id }),
              let fromIdx = items[idx].subtasks.firstIndex(where: { $0.id == fromId }),
              let toIdx = items[idx].subtasks.firstIndex(where: { $0.id == toId }) else { return }
        recordUndo(label: "排序子任务")
        var moved = items[idx].subtasks.remove(at: fromIdx)
        let prevLevel = (toIdx == 0) ? 0 : items[idx].subtasks[toIdx - 1].indentLevel
        if moved.indentLevel > prevLevel + 1 {
            moved.indentLevel = min(prevLevel + 1, 4)
        }
        moved.relation = (moved.indentLevel > prevLevel) ? .serial : .parallel
        items[idx].subtasks.insert(moved, at: toIdx)
        save()
    }

    /// Swaps a subtask with the main task (promoting the subtask to #1 and placing the old main task at subtasks[0]).
    @discardableResult
    func swapSubtaskWithMain(in item: PersonalTodoItem, subtaskId: String) -> String? {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return nil }

        recordUndo(label: "升为主任务")
        // Move the subtask to index 0 first if not already at 0
        if sIdx != 0 {
            let moved = items[idx].subtasks.remove(at: sIdx)
            items[idx].subtasks.insert(moved, at: 0)
        }

        let oldMainTitle = items[idx].title
        let oldMainCompleted = items[idx].isCompleted
        let oldMainHarness = items[idx].sourceHarness
        let oldMainReminderAt = items[idx].reminderAt
        let oldMainReminderFired = items[idx].reminderFired

        let promoted = items[idx].subtasks[0]
        items[idx].title = promoted.title
        items[idx].isCompleted = promoted.isCompleted
        items[idx].reminderAt = promoted.reminderAt
        items[idx].reminderFired = promoted.reminderFired
        if let stepHarness = promoted.harness {
            items[idx].sourceHarness = stepHarness
        }

        items[idx].subtasks[0].title = oldMainTitle
        items[idx].subtasks[0].isCompleted = oldMainCompleted
        items[idx].subtasks[0].reminderAt = oldMainReminderAt
        items[idx].subtasks[0].reminderFired = oldMainReminderFired
        if promoted.harness != nil {
            items[idx].subtasks[0].harness = oldMainHarness
        }

        save()
        return items[idx].subtasks[0].id
    }

    func toggleSubtask(in item: PersonalTodoItem, subtaskId: String) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }

        // If completing an active parent subtask that has an uncompleted indented child directly beneath it:
        // archive the finished step and promote its first uncompleted child up into its slot!
        let step = items[idx].subtasks[sIdx]
        let willComplete = !step.isCompleted
        if willComplete,
           sIdx + 1 < items[idx].subtasks.count,
           items[idx].subtasks[sIdx + 1].indentLevel > step.indentLevel {
            var childIdx: Int? = nil
            var scan = sIdx + 1
            while scan < items[idx].subtasks.count && items[idx].subtasks[scan].indentLevel > step.indentLevel {
                if !items[idx].subtasks[scan].isCompleted {
                    childIdx = scan
                    break
                }
                scan += 1
            }
            if let promoteIdx = childIdx {
                recordUndo(label: "完成子任务", wasCompletion: true)
                let promoted = items[idx].subtasks[promoteIdx]
                let promotedLevel = promoted.indentLevel
                let archivedStep = PersonalTodoItem(
                    projectName: items[idx].projectName,
                    projectPath: items[idx].projectPath,
                    title: step.title,
                    notes: "",
                    sourceHarness: step.harness ?? items[idx].sourceHarness,
                    isPinned: false,
                    isCompleted: true,
                    subtasks: [],
                    createdAt: items[idx].createdAt,
                    completedAt: Date()
                )

                items[idx].subtasks[sIdx].title = promoted.title
                items[idx].subtasks[sIdx].reminderAt = promoted.reminderAt
                items[idx].subtasks[sIdx].reminderFired = promoted.reminderFired
                if let h = promoted.harness {
                    items[idx].subtasks[sIdx].harness = h
                }
                items[idx].subtasks.remove(at: promoteIdx)

                var k = promoteIdx
                while k < items[idx].subtasks.count && items[idx].subtasks[k].indentLevel >= promotedLevel {
                    items[idx].subtasks[k].indentLevel = max(step.indentLevel, items[idx].subtasks[k].indentLevel - 1)
                    let prevL = (k == 0) ? 0 : items[idx].subtasks[k - 1].indentLevel
                    items[idx].subtasks[k].relation = (items[idx].subtasks[k].indentLevel > prevL) ? .serial : .parallel
                    k += 1
                }
                items.append(archivedStep)
                TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: subtaskId)
                save()
                return
            }
        }

        recordUndo(label: willComplete ? "完成子任务" : "取消完成", wasCompletion: willComplete)
        items[idx].subtasks[sIdx].isCompleted.toggle()
        if willComplete {
            TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: subtaskId)
        } else {
            TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: false)
        }
        save()
    }

    func updateSubtaskTitle(in item: PersonalTodoItem, subtaskId: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }),
              items[idx].subtasks[sIdx].title != trimmed else { return }
        recordUndo(label: "修改子任务")
        items[idx].subtasks[sIdx].title = trimmed
        save()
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
        recordUndo(label: "删除子任务")
        let removedLevel = items[idx].subtasks[sIdx].indentLevel
        items[idx].subtasks.remove(at: sIdx)
        TaskReminderManager.shared.dismissAlert(itemId: item.id, subtaskId: subtaskId)
        // Pull any directly nested deeper steps left by 1 level to avoid orphan indentation gaps
        var k = sIdx
        while k < items[idx].subtasks.count && items[idx].subtasks[k].indentLevel > removedLevel {
            items[idx].subtasks[k].indentLevel = max(0, items[idx].subtasks[k].indentLevel - 1)
            let prevLevel = (k == 0) ? 0 : items[idx].subtasks[k - 1].indentLevel
            items[idx].subtasks[k].relation = (items[idx].subtasks[k].indentLevel > prevLevel) ? .serial : .parallel
            k += 1
        }
        save()
    }

    func moveSubtask(in item: PersonalTodoItem, subtaskId: String, offset: Int) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }),
              let sIdx = items[idx].subtasks.firstIndex(where: { $0.id == subtaskId }) else { return }
        let target = sIdx + offset
        guard target >= 0 && target < items[idx].subtasks.count else { return }
        recordUndo(label: "排序子任务")
        let elem = items[idx].subtasks.remove(at: sIdx)
        items[idx].subtasks.insert(elem, at: target)
        save()
    }

    func delete(_ item: PersonalTodoItem) {
        guard items.contains(where: { $0.id == item.id }) else { return }
        recordUndo(label: "删除任务")
        items.removeAll { $0.id == item.id }
        TaskReminderManager.shared.dismissAllAlerts(forItemId: item.id)
        save()
    }

    func clearCompleted() {
        guard items.contains(where: \.isCompleted) else { return }
        recordUndo(label: "清空已完成")
        items.removeAll { $0.isCompleted }
        save()
    }

    private func load() {
        if let data = try? Data(contentsOf: storageURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode([PersonalTodoItem].self, from: data) {
                self.items = decoded
            }
        }
        if let pData = try? Data(contentsOf: projectsURL),
           let decodedProjects = try? JSONDecoder().decode([String].self, from: pData) {
            self.customProjects = decodedProjects
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(items) else { return }
        let url = storageURL
        ioQueue.async {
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
