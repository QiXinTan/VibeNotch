//
//  TodosView.swift
//  VibeNotchMulti
//
//  Primary Dynamic Island & Desktop Floating Todo View (3-Tier Hierarchy):
//  - Tier 0 [标题 / 题目]: Top-level card; ONLY completing the 标题 moves it into 「已完成」
//  - Tier 1 [题目下的主任务] (indentLevel == 0): Added under 标题, placed at the end by default, no 串/并行 tag
//  - Tier 2+ [小任务 / 子任务] (indentLevel >= 1): Added from any 主任务 or 子任务 via「+并行 / +串行」, auto-indented!
//

import AppKit
import SwiftUI

private enum TodoHarnessFilter: Hashable {
    case all
    case harness(AgentHarness)
    case manualSelf

    var label: String {
        switch self {
        case .all: return "全部"
        case .harness(.claudeCode): return "Claude"
        case .harness(.antigravity): return "AGY"
        case .harness(.codex): return "Codex"
        case .manualSelf: return "自己"
        }
    }
}

private struct ComposerDraftStep: Identifiable, Equatable {
    let id: UUID
    var title: String
    /// `0` = 题目下的主任务（无串/并行标签）；`>= 1` = 自动缩进的串/并行小任务
    var indentLevel: Int
    var relation: StepRelation

    init(id: UUID = UUID(), title: String = "", indentLevel: Int = 0, relation: StepRelation = .serial) {
        self.id = id
        self.title = title
        self.indentLevel = max(0, min(indentLevel, PersonalSubtask.maxIndentLevel))
        self.relation = relation
    }
}

private enum ComposerFocusTarget: Hashable {
    case mainTitle
    case step(UUID)
}

private struct ProjectTaskSection: Identifiable {
    let id: String
    let projectName: String
    let projectPath: String?
    let isGlobal: Bool
    let items: [PersonalTodoItem]
}

struct TodosView: View {
    @ObservedObject var todoStore: TodoStore
    @ObservedObject private var projectsStore = RecentProjectsStore.shared
    @ObservedObject private var rewards = TaskRewardEngine.shared

    @State private var selectedProjectFilter: String? = nil
    @State private var selectedHarnessFilter: TodoHarnessFilter = .all

    // Smart New-Title & 3-Tier Task Builder Composer State
    @State private var draftProject: String = ""
    @State private var draftHarness: AgentHarness? = .claudeCode
    @State private var newTodoText: String = ""
    @State private var showDraftTopicNote: Bool = false
    @State private var draftTopicNote: String = ""
    @State private var draftTopicNoteFocusToken: Int = 0
    @State private var draftSteps: [ComposerDraftStep] = []
    @State private var disableAutoSplitForDraft: Bool = false
    @State private var overrideDraftPlanKind: StepRelation? = nil
    @FocusState private var composerFocus: ComposerFocusTarget?
    @State private var topComposerKeyMonitor: Any? = nil

    @State private var isAddingProject: Bool = false
    @State private var newProjectName: String = ""
    @State private var showCompleted: Bool = false
    @State private var copiedTodoId: String? = nil
    @State private var expandedTodoId: String? = nil
    @State private var focusedTopicId: String? = nil
    @State private var openTopicNoteIds: Set<String> = []
    @State private var collapsedTodoIds: Set<String> = []
    @State private var collapsedProjectKeys: Set<String> = []
    @State private var inlineProjectAddKey: String? = nil
    @State private var inlineProjectAddText: String = ""
    @FocusState private var isInlineProjectAddFocused: Bool

    // 120fps pure GPU-transform drag state (zero mid-drag mutations!)
    @StateObject private var autoScroller = ScrollViewAutoScroller()

    @State private var draggingTodoId: String? = nil
    @State private var cardFrameCache = FrameCache()
    @State private var frozenCardIds: [String] = []
    @State private var frozenCardFrames: [CGRect] = []
    @State private var cardOriginIdx: Int = 0
    @State private var cardTargetIdx: Int = 0
    @State private var cardDragStartPoint: CGPoint = .zero
    @State private var cardLastLocation: CGPoint = .zero
    @State private var cardDragOffsetY: CGFloat = 0
    @State private var settlingCardId: String? = nil
    @State private var settlingCardOffsetY: CGFloat = 0
    @State private var combineTargetTodoId: String? = nil
    @State private var collapsedDropProjectKey: String? = nil

    // Cross-card task transfer & universal detach-to-new-title
    @State private var externalStepSourceTodoId: String? = nil
    @State private var externalStepId: String? = nil
    @State private var externalStepTargetTodoId: String? = nil
    @State private var externalStepTargetProjectKey: String? = nil
    @State private var externalStepDetachStandalone: Bool = false
    @State private var lastExternalStepPoint: CGPoint = .zero

    @State private var draggingProjectKey: String? = nil
    @State private var sectionFrameCache = FrameCache()
    @State private var frozenSectionKeys: [String] = []
    @State private var frozenSectionFrames: [CGRect] = []
    @State private var sectionOriginIdx: Int = 0
    @State private var sectionTargetIdx: Int = 0
    @State private var sectionDragStartY: CGFloat = 0
    @State private var sectionDragOffsetY: CGFloat = 0
    @State private var settlingSectionKey: String? = nil
    @State private var settlingSectionOffsetY: CGFloat = 0
    @State private var didJustDragProject: Bool = false

    private var recentProjects: [RecentProject] {
        var seen = Set<String>()
        var result: [RecentProject] = []
        var pendingCounts: [String: Int] = [:]

        for item in todoStore.pendingItems {
            pendingCounts[item.projectName.lowercased(), default: 0] += 1
        }

        for proj in projectsStore.projects {
            let key = proj.name.lowercased()
            if key != RecentProjectsStore.globalPlanName.lowercased(), seen.insert(key).inserted {
                result.append(proj)
            }
        }
        for item in todoStore.pendingItems {
            let key = item.projectName.lowercased()
            if key != RecentProjectsStore.globalPlanName.lowercased(), seen.insert(key).inserted {
                result.append(RecentProject(name: item.projectName, path: item.projectPath, lastActive: item.createdAt, isPinned: false))
            }
        }
        return result.sorted { a, b in
            let ua = projectsStore.usageCount(for: a.name)
            let ub = projectsStore.usageCount(for: b.name)
            if ua != ub { return ua > ub }
            let ta = pendingCounts[a.name.lowercased(), default: 0]
            let tb = pendingCounts[b.name.lowercased(), default: 0]
            if ta != tb { return ta > tb }
            if a.isPinned != b.isPinned { return a.isPinned }
            return a.lastActive > b.lastActive
        }
    }

    private var effectiveDraftProject: String {
        if !draftProject.isEmpty { return draftProject }
        if let filter = selectedProjectFilter { return filter }
        return RecentProjectsStore.globalPlanName
    }

    private var filteredPending: [PersonalTodoItem] {
        todoStore.pendingItems.filter { item in
            if let proj = selectedProjectFilter,
               item.projectName.caseInsensitiveCompare(proj) != .orderedSame {
                return false
            }
            switch selectedHarnessFilter {
            case .all: return true
            case .harness(let h): return item.sourceHarness == h
            case .manualSelf: return item.sourceHarness == nil
            }
        }
    }

    private var filteredCompleted: [PersonalTodoItem] {
        todoStore.completedItems.filter { item in
            if let proj = selectedProjectFilter,
               item.projectName.caseInsensitiveCompare(proj) != .orderedSame {
                return false
            }
            switch selectedHarnessFilter {
            case .all: return true
            case .harness(let h): return item.sourceHarness == h
            case .manualSelf: return item.sourceHarness == nil
            }
        }
    }

    private var groupedPendingSections: [ProjectTaskSection] {
        let globalKey = RecentProjectsStore.globalPlanName.lowercased()
        var orderKeys: [String] = []
        var groupedItems: [String: [PersonalTodoItem]] = [:]
        var canonicalNames: [String: String] = [:]
        var resolvedPaths: [String: String] = [:]

        for proj in recentProjects {
            let key = proj.name.lowercased()
            canonicalNames[key] = proj.name
            if let path = proj.path, !path.isEmpty {
                resolvedPaths[key] = path
            }
        }

        for item in filteredPending {
            let trimmed = item.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmed.isEmpty ? RecentProjectsStore.globalPlanName : trimmed
            let key = displayName.lowercased()
            if groupedItems[key] == nil {
                orderKeys.append(key)
                if canonicalNames[key] == nil {
                    canonicalNames[key] = displayName
                }
            }
            if resolvedPaths[key] == nil, let p = item.projectPath, !p.isEmpty {
                resolvedPaths[key] = p
            }
            groupedItems[key, default: []].append(item)
        }

        let sections = orderKeys.map { key -> ProjectTaskSection in
            let name = canonicalNames[key] ?? RecentProjectsStore.globalPlanName
            return ProjectTaskSection(
                id: key,
                projectName: name,
                projectPath: resolvedPaths[key],
                isGlobal: key == globalKey,
                items: groupedItems[key] ?? []
            )
        }

        return sections.sorted { a, b in
            let oa = projectsStore.manualOrderIndex(for: a.projectName)
            let ob = projectsStore.manualOrderIndex(for: b.projectName)
            if let oa, let ob, oa != ob { return oa < ob }
            if oa != nil && ob == nil { return true }
            if oa == nil && ob != nil { return false }

            let aPinned = a.items.contains(where: \.isPinned)
            let bPinned = b.items.contains(where: \.isPinned)
            if aPinned != bPinned { return aPinned }

            let ua = a.isGlobal ? -1 : projectsStore.usageCount(for: a.projectName)
            let ub = b.isGlobal ? -1 : projectsStore.usageCount(for: b.projectName)
            if ua != ub { return ua > ub }

            if a.items.count != b.items.count { return a.items.count > b.items.count }
            return a.projectName.localizedCaseInsensitiveCompare(b.projectName) == .orderedAscending
        }
    }

    private var visiblePendingOrder: [PersonalTodoItem] {
        if selectedProjectFilter == nil {
            return groupedPendingSections.flatMap { section in
                collapsedProjectKeys.contains(section.id) ? [] : section.items
            }
        }
        return filteredPending
    }

    // MARK: - Zero-Jump Cursor-Accurate Card Drag & Merge Engine

    private func visualOffsetForCard(_ id: String) -> CGFloat {
        if draggingTodoId == id {
            return cardDragOffsetY
        }
        if settlingCardId == id {
            return settlingCardOffsetY
        }
        guard draggingTodoId != nil,
              collapsedDropProjectKey == nil,
              let itemIdx = frozenCardIds.firstIndex(of: id),
              cardOriginIdx < frozenCardFrames.count else { return 0 }
        let spacing: CGFloat = selectedProjectFilter == nil ? 2.5 : 3.5
        return DragReorderMath.siblingDisplacement(
            itemIdx: itemIdx,
            originIdx: cardOriginIdx,
            targetIdx: cardTargetIdx,
            draggedHeight: frozenCardFrames[cardOriginIdx].height,
            spacing: spacing
        )
    }

    private func visualOffsetForSection(_ key: String) -> CGFloat {
        if draggingProjectKey == key {
            return sectionDragOffsetY
        }
        if settlingSectionKey == key {
            return settlingSectionOffsetY
        }
        guard draggingProjectKey != nil,
              let itemIdx = frozenSectionKeys.firstIndex(of: key),
              sectionOriginIdx < frozenSectionFrames.count else { return 0 }
        return DragReorderMath.siblingDisplacement(
            itemIdx: itemIdx,
            originIdx: sectionOriginIdx,
            targetIdx: sectionTargetIdx,
            draggedHeight: frozenSectionFrames[sectionOriginIdx].height,
            spacing: 8
        )
    }

    private func handleCardDragChanged(todoId: String, location: CGPoint, startLocation: CGPoint) {
        if draggingTodoId == nil {
            let orderedIds = visiblePendingOrder.map(\.id)
            guard let originIdx = orderedIds.firstIndex(of: todoId) else { return }
            frozenCardIds = orderedIds
            frozenCardFrames = orderedIds.map { cardFrameCache.frames[$0] ?? .zero }
            cardOriginIdx = originIdx
            cardTargetIdx = originIdx
            cardDragStartPoint = startLocation
            cardLastLocation = location
            cardDragOffsetY = 0
            settlingCardId = nil
            settlingCardOffsetY = 0
            combineTargetTodoId = nil
            collapsedDropProjectKey = nil
            draggingTodoId = todoId
            autoScroller.start { docY in
                guard self.draggingTodoId == todoId else { return }
                let nextPt = CGPoint(x: self.cardLastLocation.x, y: docY)
                self.cardLastLocation = nextPt
                self.updateCardDragPosition(todoId: todoId, location: nextPt)
            }
        }
        cardLastLocation = location
        updateCardDragPosition(todoId: todoId, location: location)
    }

    private func updateCardDragPosition(todoId: String, location: CGPoint) {
        let dy = location.y - cardDragStartPoint.y
        cardDragOffsetY = dy

        if selectedProjectFilter == nil {
            if let collapsedSec = groupedPendingSections.first(where: { sec in
                guard collapsedProjectKeys.contains(sec.id), let f = sectionFrameCache.frames[sec.id] else { return false }
                return location.y >= f.minY && location.y <= f.maxY
            }) {
                if collapsedDropProjectKey != collapsedSec.id {
                    TaskHaptics.toggleFold()
                    collapsedDropProjectKey = collapsedSec.id
                    combineTargetTodoId = nil
                }
                return
            }
        }
        if collapsedDropProjectKey != nil {
            collapsedDropProjectKey = nil
        }

        guard cardOriginIdx < frozenCardFrames.count else { return }
        let spacing: CGFloat = selectedProjectFilter == nil ? 2.5 : 3.5
        let draggedHeight = frozenCardFrames[cardOriginIdx].height
        let shift = draggedHeight + spacing

        var nextIdx = max(0, min(cardTargetIdx, frozenCardIds.count - 1))

        while nextIdx > 0 {
            let vfAbove: CGRect
            if nextIdx <= cardOriginIdx {
                vfAbove = frozenCardFrames[nextIdx - 1]
            } else {
                vfAbove = frozenCardFrames[nextIdx].offsetBy(dx: 0, dy: -shift)
            }
            let edge = min(8.5, vfAbove.height * 0.23)
            if location.y < vfAbove.minY + edge {
                nextIdx -= 1
                continue
            }
            break
        }

        while nextIdx + 1 < frozenCardIds.count {
            let vfBelow: CGRect
            if nextIdx >= cardOriginIdx {
                vfBelow = frozenCardFrames[nextIdx + 1]
            } else {
                vfBelow = frozenCardFrames[nextIdx].offsetBy(dx: 0, dy: shift)
            }
            let edge = min(8.5, vfBelow.height * 0.23)
            if location.y > vfBelow.maxY - edge {
                nextIdx += 1
                continue
            }
            break
        }

        if nextIdx != cardTargetIdx {
            cardTargetIdx = nextIdx
        }

        // Hovering inside another 标题卡片's body merges dragged card as the last 主任务 under that 标题!
        var hitId: String? = nil
        for idx in frozenCardIds.indices where idx != cardOriginIdx {
            let otherId = frozenCardIds[idx]
            guard otherId != todoId else { continue }
            let disp = DragReorderMath.siblingDisplacement(
                itemIdx: idx,
                originIdx: cardOriginIdx,
                targetIdx: cardTargetIdx,
                draggedHeight: draggedHeight,
                spacing: spacing
            )
            let vf = frozenCardFrames[idx].offsetBy(dx: 0, dy: disp)
            guard vf.height > 8 else { continue }
            let edge = min(8.5, vf.height * 0.23)
            if location.y >= vf.minY + edge && location.y <= vf.maxY - edge {
                hitId = otherId
                break
            }
        }

        if combineTargetTodoId != hitId {
            if hitId != nil {
                TaskHaptics.toggleFold()
            }
            withAnimation(.easeInOut(duration: 0.12)) {
                combineTargetTodoId = hitId
            }
        }
    }

    private func handleCardDragEnded() {
        autoScroller.stop()
        guard let dragged = draggingTodoId else { return }
        let combineTarget = combineTargetTodoId
        let collapsedProjKey = collapsedDropProjectKey
        let originIdx = cardOriginIdx
        let targetIdx = cardTargetIdx
        let dy = cardDragOffsetY
        let frames = frozenCardFrames
        let ids = frozenCardIds

        if let combineTarget {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                draggingTodoId = nil
                combineTargetTodoId = nil
                collapsedDropProjectKey = nil
                cardDragOffsetY = 0
            }
            TaskHaptics.toggleFold()
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                collapsedTodoIds.remove(combineTarget)
                todoStore.nestMainItem(dragged, into: combineTarget, asSubtaskRelation: nil)
            }
            return
        }

        if let collapsedProjKey,
           let section = groupedPendingSections.first(where: { $0.id == collapsedProjKey }) {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                draggingTodoId = nil
                combineTargetTodoId = nil
                collapsedDropProjectKey = nil
                cardDragOffsetY = 0
            }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                collapsedProjectKeys.remove(section.id)
                todoStore.moveMainItem(fromId: dragged, toProjectName: section.projectName, projectPath: section.projectPath)
            }
            return
        }

        let residual = DragReorderMath.residualSettleOffset(
            originIdx: originIdx,
            targetIdx: targetIdx,
            dragOffsetY: dy,
            frozenFrames: frames
        )

        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if targetIdx != originIdx && targetIdx >= 0 && targetIdx < ids.count {
                todoStore.reorderMainItem(fromId: dragged, toId: ids[targetIdx])
            }
            draggingTodoId = nil
            combineTargetTodoId = nil
            collapsedDropProjectKey = nil
            cardDragOffsetY = 0
            settlingCardId = dragged
            settlingCardOffsetY = residual
        }

        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                settlingCardOffsetY = 0
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            if settlingCardId == dragged {
                settlingCardId = nil
            }
        }
    }

    // MARK: - Universal External Step Drag (Transfer Into Another 标题 OR Detach to Standalone 标题!)

    private func handleStepExternalDragChanged(sourceTodoId: String, stepId: String, location: CGPoint?) {
        guard let loc = location else {
            if externalStepSourceTodoId == sourceTodoId {
                autoScroller.stop()
                withAnimation(.easeInOut(duration: 0.14)) {
                    externalStepSourceTodoId = nil
                    externalStepId = nil
                    externalStepTargetTodoId = nil
                    externalStepTargetProjectKey = nil
                    externalStepDetachStandalone = false
                }
            }
            return
        }
        lastExternalStepPoint = loc
        if externalStepSourceTodoId != sourceTodoId || externalStepId != stepId {
            externalStepSourceTodoId = sourceTodoId
            externalStepId = stepId
            autoScroller.start { docY in
                guard self.externalStepSourceTodoId == sourceTodoId else { return }
                let pt = CGPoint(x: self.lastExternalStepPoint.x, y: docY)
                self.lastExternalStepPoint = pt
                self.updateExternalStepTarget(sourceTodoId: sourceTodoId, location: pt)
            }
        }
        updateExternalStepTarget(sourceTodoId: sourceTodoId, location: loc)
    }

    private func updateExternalStepTarget(sourceTodoId: String, location loc: CGPoint) {
        if let targetCard = visiblePendingOrder.first(where: { other in
            guard other.id != sourceTodoId, let frame = cardFrameCache.frames[other.id] else { return false }
            return loc.y >= frame.minY + 4 && loc.y <= frame.maxY - 4
        }) {
            if externalStepTargetTodoId != targetCard.id || externalStepTargetProjectKey != nil || externalStepDetachStandalone {
                TaskHaptics.toggleFold()
                withAnimation(.easeInOut(duration: 0.12)) {
                    externalStepTargetTodoId = targetCard.id
                    externalStepTargetProjectKey = nil
                    externalStepDetachStandalone = false
                }
            }
            return
        }

        if selectedProjectFilter == nil,
           let targetSection = groupedPendingSections.first(where: { sec in
               guard let frame = sectionFrameCache.frames[sec.id] else { return false }
               return loc.y >= frame.minY && loc.y <= frame.minY + 36
           }) {
            if externalStepTargetProjectKey != targetSection.id || externalStepTargetTodoId != nil || externalStepDetachStandalone {
                TaskHaptics.toggleFold()
                withAnimation(.easeInOut(duration: 0.12)) {
                    externalStepTargetProjectKey = targetSection.id
                    externalStepTargetTodoId = nil
                    externalStepDetachStandalone = false
                }
            }
            return
        }

        if !externalStepDetachStandalone || externalStepTargetTodoId != nil || externalStepTargetProjectKey != nil {
            withAnimation(.easeInOut(duration: 0.12)) {
                externalStepTargetTodoId = nil
                externalStepTargetProjectKey = nil
                externalStepDetachStandalone = true
            }
        }
    }

    private func handleStepExternalDragEnded(sourceTodoId: String, stepId: String) {
        autoScroller.stop()
        let targetCardId = externalStepTargetTodoId
        let targetProjKey = externalStepTargetProjectKey
        let shouldDetachStandalone = externalStepDetachStandalone

        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            externalStepSourceTodoId = nil
            externalStepId = nil
            externalStepTargetTodoId = nil
            externalStepTargetProjectKey = nil
            externalStepDetachStandalone = false

            if let targetCardId {
                collapsedTodoIds.remove(targetCardId)
                todoStore.moveSubtask(stepId, from: sourceTodoId, to: targetCardId)
            } else if let targetProjKey,
                      let section = groupedPendingSections.first(where: { $0.id == targetProjKey }) {
                collapsedProjectKeys.remove(section.id)
                todoStore.detachSubtaskToMain(
                    stepId,
                    from: sourceTodoId,
                    toProjectName: section.projectName,
                    projectPath: section.projectPath
                )
            } else if shouldDetachStandalone {
                todoStore.detachSubtaskToMain(stepId, from: sourceTodoId)
            }
        }
    }

    // MARK: - Project Section Reorder

    private func handleProjectDragChanged(sectionKey: String, locationY: CGFloat, startLocationY: CGFloat) {
        if draggingProjectKey == nil {
            let keys = groupedPendingSections.map(\.id)
            guard let originIdx = keys.firstIndex(of: sectionKey) else { return }
            frozenSectionKeys = keys
            frozenSectionFrames = keys.map { sectionFrameCache.frames[$0] ?? .zero }
            sectionOriginIdx = originIdx
            sectionTargetIdx = originIdx
            sectionDragStartY = startLocationY
            sectionDragOffsetY = 0
            settlingSectionKey = nil
            settlingSectionOffsetY = 0
            draggingProjectKey = sectionKey
            didJustDragProject = true
            autoScroller.start { docY in
                guard self.draggingProjectKey == sectionKey else { return }
                self.updateProjectDragPosition(locationY: docY)
            }
        }
        updateProjectDragPosition(locationY: locationY)
    }

    private func updateProjectDragPosition(locationY: CGFloat) {
        let dy = locationY - sectionDragStartY
        sectionDragOffsetY = dy

        let nextIdx = DragReorderMath.computeTargetIndex(
            originIdx: sectionOriginIdx,
            currentTargetIdx: sectionTargetIdx,
            dragOffsetY: dy,
            frozenFrames: frozenSectionFrames,
            maxOverlap: 56
        )
        if nextIdx != sectionTargetIdx {
            sectionTargetIdx = nextIdx
        }
    }

    private func handleProjectDragEnded() {
        autoScroller.stop()
        guard let draggedKey = draggingProjectKey else { return }
        let originIdx = sectionOriginIdx
        let targetIdx = sectionTargetIdx
        let dy = sectionDragOffsetY
        let frames = frozenSectionFrames
        let keys = frozenSectionKeys

        let residual = DragReorderMath.residualSettleOffset(
            originIdx: originIdx,
            targetIdx: targetIdx,
            dragOffsetY: dy,
            frozenFrames: frames
        )

        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if targetIdx != originIdx && targetIdx >= 0 && targetIdx < keys.count {
                projectsStore.reorderProjectGroups(
                    currentVisibleKeys: keys,
                    fromKey: draggedKey,
                    toKey: keys[targetIdx]
                )
            }
            draggingProjectKey = nil
            sectionDragOffsetY = 0
            settlingSectionKey = draggedKey
            settlingSectionOffsetY = residual
        }

        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                settlingSectionOffsetY = 0
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            if settlingSectionKey == draggedKey {
                settlingSectionKey = nil
            }
            didJustDragProject = false
        }
    }

    private func computeSummaryCounts() -> (
        projectCounts: [String: Int],
        harnessCounts: (all: Int, claude: Int, agy: Int, codex: Int, manual: Int)
    ) {
        var projectCounts: [String: Int] = [:]
        var allCount = 0, claudeCount = 0, agyCount = 0, codexCount = 0, selfCount = 0
        for item in todoStore.pendingItems {
            projectCounts[item.projectName.lowercased(), default: 0] += 1
            if let proj = selectedProjectFilter,
               item.projectName.caseInsensitiveCompare(proj) != .orderedSame {
                continue
            }
            allCount += 1
            switch item.sourceHarness {
            case .claudeCode: claudeCount += 1
            case .antigravity: agyCount += 1
            case .codex: codexCount += 1
            case nil: selfCount += 1
            }
        }
        return (projectCounts, (all: allCount, claude: claudeCount, agy: agyCount, codex: codexCount, manual: selfCount))
    }

    var body: some View {
        let counts = computeSummaryCounts()
        let cachedRecentProjects = recentProjects
        let cachedSections = selectedProjectFilter == nil ? groupedPendingSections : []

        VStack(spacing: 0) {
            // 1. Project Filter Bar + 1-Click Undo + Optional AI Filter + RPG Pill
            recentProjectsBar(
                cachedRecentProjects: cachedRecentProjects,
                projectCounts: counts.projectCounts,
                harnessCounts: counts.harnessCounts
            )
            .padding(.horizontal, 10)
            .padding(.top, 5)
            .padding(.bottom, 6)

            // 2. Smart New-Title & 3-Tier Task Builder Composer
            quickAddComposer(cachedRecentProjects: cachedRecentProjects)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

            // 3. In-panel Due Reminder Strip
            DueReminderBannerStrip()

            Divider()
                .background(Color.white.opacity(0.08))

            // 4. Todo Items List
            if filteredPending.isEmpty && filteredCompleted.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: selectedProjectFilter == nil ? 8 : 3.5) {
                        if selectedProjectFilter == nil {
                            ForEach(Array(cachedSections.enumerated()), id: \.element.id) { idx, section in
                                projectGroupCard(
                                    section,
                                    sectionIndex: idx,
                                    allSections: cachedSections,
                                    cachedRecentProjects: cachedRecentProjects
                                )
                            }
                        } else {
                            ForEach(filteredPending) { item in
                                pendingTodoRow(item, cachedRecentProjects: cachedRecentProjects)
                            }
                        }

                        if !filteredCompleted.isEmpty {
                            completedSection(cachedRecentProjects: cachedRecentProjects)
                                .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .background(
                        ScrollViewFinder { sv in
                            if autoScroller.scrollView !== sv {
                                autoScroller.scrollView = sv
                            }
                            ScrollActivityTracker.shared.attach(scrollView: sv)
                        }
                    )
                    .coordinateSpace(name: "todoListSpace")
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if let confetti = rewards.confettiEvent {
                CelebrationConfettiOverlay(event: confetti)
                    .id(confetti.id)
                    .ignoresSafeArea()
            }
        }
        .overlay(alignment: .top) {
            if let banner = rewards.activeBanner {
                AchievementToastBanner(event: banner)
                    .id(banner.id)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if let notice = todoStore.undoNotice {
                HStack(spacing: 5) {
                    Text(notice)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(Color(red: 0.11, green: 0.12, blue: 0.14).opacity(0.95))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
                        )
                )
                .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    if expandedTodoId != nil {
                        expandedTodoId = nil
                    }
                    if inlineProjectAddKey != nil {
                        inlineProjectAddKey = nil
                        inlineProjectAddText = ""
                    }
                    if let prevId = focusedTopicId,
                       todoStore.items.first(where: { $0.id == prevId })?.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                        openTopicNoteIds.remove(prevId)
                        focusedTopicId = nil
                    }
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
        }
        .onChange(of: composerFocus) { _, newFocus in
            if newFocus != nil {
                installTopComposerKeyMonitor()
            } else {
                removeTopComposerKeyMonitor()
            }
        }
        .onAppear {
            projectsStore.refresh()
            TodoKeyboardUndoCoordinator.shared.retain()
        }
        .onDisappear {
            removeTopComposerKeyMonitor()
            TodoKeyboardUndoCoordinator.shared.release()
            autoScroller.stop()
        }
    }

    @ViewBuilder
    private func projectGroupCard(
        _ section: ProjectTaskSection,
        sectionIndex: Int,
        allSections: [ProjectTaskSection],
        cachedRecentProjects: [RecentProject]
    ) -> some View {
        let isCollapsed = collapsedProjectKeys.contains(section.id)
        let isDraggingThisSection = draggingProjectKey == section.id
        let isSettlingThisSection = settlingSectionKey == section.id
        let isDetachTarget = externalStepTargetProjectKey == section.id
        let isCollapsedDropTarget = collapsedDropProjectKey == section.id
        let containsDraggedCard =
            (draggingTodoId != nil && section.items.contains(where: { $0.id == draggingTodoId }))
            || (settlingCardId != nil && section.items.contains(where: { $0.id == settlingCardId }))
            || (externalStepSourceTodoId != nil && section.items.contains(where: { $0.id == externalStepSourceTodoId }))
        let headerBanner: String? = isDetachTarget ? "⬆ 独立为新标题" : (isCollapsedDropTarget ? "移入此项目" : nil)

        VStack(alignment: .leading, spacing: 0) {
            ProjectGroupHeader(
                title: section.projectName,
                count: section.items.count,
                isGlobal: section.isGlobal,
                isCollapsed: isCollapsed,
                isDraggingSection: isDraggingThisSection,
                detachBannerText: headerBanner,
                canMoveUp: sectionIndex > 0,
                canMoveDown: sectionIndex + 1 < allSections.count,
                suppressTap: didJustDragProject || isDraggingThisSection,
                onToggleCollapse: {
                    TaskHaptics.toggleFold()
                    if isCollapsed {
                        collapsedProjectKeys.remove(section.id)
                    } else {
                        collapsedProjectKeys.insert(section.id)
                    }
                },
                onQuickAddHere: {
                    TaskHaptics.toggleFold()
                    collapsedProjectKeys.remove(section.id)
                    if inlineProjectAddKey == section.id && inlineProjectAddText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        inlineProjectAddKey = nil
                    } else {
                        expandedTodoId = nil
                        inlineProjectAddKey = section.id
                        inlineProjectAddText = ""
                        draftProject = section.isGlobal ? "" : section.projectName
                        if !section.isGlobal {
                            projectsStore.recordUsage(projectName: section.projectName)
                        }
                    }
                    if inlineProjectAddKey == section.id {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            if inlineProjectAddKey == section.id {
                                isInlineProjectAddFocused = true
                            }
                        }
                    }
                },
                onFilterProject: {
                    selectedProjectFilter = section.projectName
                    draftProject = section.isGlobal ? "" : section.projectName
                    if !section.isGlobal {
                        projectsStore.recordUsage(projectName: section.projectName)
                    }
                },
                onMoveToTop: {
                    let keys = allSections.map(\.id)
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        projectsStore.moveProjectGroupToTop(currentVisibleKeys: keys, key: section.id)
                    }
                },
                onMoveStep: { delta in
                    let targetIdx = sectionIndex + delta
                    guard targetIdx >= 0 && targetIdx < allSections.count else { return }
                    let keys = allSections.map(\.id)
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        projectsStore.reorderProjectGroups(currentVisibleKeys: keys, fromKey: section.id, toKey: allSections[targetIdx].id)
                    }
                },
                onHeaderDragChanged: { locY, startY in
                    handleProjectDragChanged(sectionKey: section.id, locationY: locY, startLocationY: startY)
                },
                onHeaderDragEnded: {
                    handleProjectDragEnded()
                }
            )

            if inlineProjectAddKey == section.id {
                inlineProjectComposer(for: section)
                    .padding(.top, 2)
                    .padding(.horizontal, 2)
                    .transition(.opacity)
            }

            SmoothAccordion(isExpanded: !isCollapsed, unclipWhenSettled: true) {
                VStack(spacing: 2.5) {
                    ForEach(section.items) { item in
                        pendingTodoRow(item, cachedRecentProjects: cachedRecentProjects)
                    }
                }
                .padding(.top, 2)
                .padding(.horizontal, 2)
                .padding(.bottom, 3)
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("todoListSpace"))
        } action: { frame in
            if draggingTodoId == nil && draggingProjectKey == nil {
                sectionFrameCache.frames[section.id] = frame
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill((isDraggingThisSection || headerBanner != nil) ? Color.white.opacity(0.065) : Color.white.opacity(0.024))
                .shadow(
                    color: isDraggingThisSection ? .black.opacity(0.45) : .clear,
                    radius: isDraggingThisSection ? 12 : 0,
                    y: isDraggingThisSection ? 5 : 0
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(
                    (isDraggingThisSection || headerBanner != nil) ? TerminalColors.amber.opacity(0.55) : Color.white.opacity(0.06),
                    lineWidth: (isDraggingThisSection || headerBanner != nil) ? 1.0 : 0.7
                )
        )
        .offset(y: visualOffsetForSection(section.id))
        .transaction { tx in
            if isDraggingThisSection {
                tx.animation = nil
            }
        }
        .animation(
            draggingProjectKey != nil && !isDraggingThisSection
                ? .interactiveSpring(response: 0.24, dampingFraction: 0.86)
                : nil,
            value: sectionTargetIdx
        )
        .scaleEffect(isDraggingThisSection ? 1.012 : 1.0)
        .zIndex((isDraggingThisSection || isSettlingThisSection) ? 110 : (containsDraggedCard ? 95 : 0))
    }

    @ViewBuilder
    private func inlineProjectComposer(for section: ProjectTaskSection) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "circle")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.36))

            TextField("在「\(section.projectName)」新建标题，回车连加（空行回车关闭）…", text: $inlineProjectAddText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(.white)
                .focused($isInlineProjectAddFocused)
                .onSubmit {
                    submitInlineProjectTodo(for: section)
                }
                .onExitCommand {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        inlineProjectAddKey = nil
                        inlineProjectAddText = ""
                    }
                }

            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                    inlineProjectAddKey = nil
                    inlineProjectAddText = ""
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(.white.opacity(0.42))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.065))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private func submitInlineProjectTodo(for section: ProjectTaskSection) {
        let trimmed = inlineProjectAddText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                inlineProjectAddKey = nil
            }
            return
        }
        if !section.isGlobal {
            projectsStore.recordUsage(projectName: section.projectName)
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            _ = todoStore.add(
                rawTitle: trimmed,
                defaultProject: section.projectName,
                projectPath: section.projectPath,
                sourceHarness: draftHarness
            )
        }
        inlineProjectAddText = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            isInlineProjectAddFocused = true
        }
    }

    private func topicNotesOpenBinding(for item: PersonalTodoItem) -> Binding<Bool> {
        Binding(
            get: { openTopicNoteIds.contains(item.id) },
            set: { open in
                if open {
                    openTopicNoteIds.insert(item.id)
                } else {
                    openTopicNoteIds.remove(item.id)
                    if focusedTopicId == item.id {
                        focusedTopicId = nil
                    }
                }
            }
        )
    }

    private func handleTopicFocusTap(_ item: PersonalTodoItem) {
        if openTopicNoteIds.contains(item.id) {
            openTopicNoteIds.remove(item.id)
            if focusedTopicId == item.id {
                focusedTopicId = nil
            }
        } else {
            if let prevId = focusedTopicId,
               prevId != item.id,
               todoStore.items.first(where: { $0.id == prevId })?.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                openTopicNoteIds.remove(prevId)
            }
            focusedTopicId = item.id
            openTopicNoteIds.insert(item.id)
        }
    }

    private func pendingTodoRow(_ item: PersonalTodoItem, cachedRecentProjects: [RecentProject]) -> some View {
        let isDraggingThis = draggingTodoId == item.id
        let isSettlingThis = settlingCardId == item.id
        let isExternalStepSource = externalStepSourceTodoId == item.id

        let cardHighlight: CardDropHighlight? = {
            if combineTargetTodoId == item.id {
                return .appendMainTaskFromCard
            }
            if externalStepTargetTodoId == item.id {
                return .appendMainTaskFromExternalStep
            }
            return nil
        }()

        let extFloatingBanner: String? = {
            guard isExternalStepSource else { return nil }
            if externalStepTargetTodoId != nil {
                return "＋ 移入该标题"
            }
            if let projKey = externalStepTargetProjectKey,
               let sec = groupedPendingSections.first(where: { $0.id == projKey }) {
                return "⬆ 独立至「\(shortComposerProjectLabel(sec.projectName))」"
            }
            if externalStepDetachStandalone {
                return "⬆ 松手独立为新标题"
            }
            return nil
        }()

        return TodoRow(
            item: item,
            todoStore: todoStore,
            recentProjects: cachedRecentProjects,
            isCopied: copiedTodoId == item.id,
            showProjectBadge: false,
            isDraggingCard: isDraggingThis,
            dropHighlight: cardHighlight,
            externalStepFloatingBanner: extFloatingBanner,
            onCardDragChanged: { loc, startLoc in
                handleCardDragChanged(todoId: item.id, location: loc, startLocation: startLoc)
            },
            onCardDragEnded: {
                handleCardDragEnded()
            },
            onStepExternalDragChanged: { stepId, loc in
                handleStepExternalDragChanged(sourceTodoId: item.id, stepId: stepId, location: loc)
            },
            onStepExternalDragEnded: { stepId in
                handleStepExternalDragEnded(sourceTodoId: item.id, stepId: stepId)
            },
            isExpanded: Binding(
                get: { expandedTodoId == item.id },
                set: { open in
                    if open {
                        expandedTodoId = item.id
                    } else if expandedTodoId == item.id {
                        expandedTodoId = nil
                    }
                }
            ),
            isTopicNotesOpen: topicNotesOpenBinding(for: item),
            onFocusTopicTap: {
                handleTopicFocusTap(item)
            },
            isTreeCollapsed: Binding(
                get: { collapsedTodoIds.contains(item.id) },
                set: { collapsed in
                    if collapsed {
                        collapsedTodoIds.insert(item.id)
                    } else {
                        collapsedTodoIds.remove(item.id)
                    }
                }
            ),
            onCopy: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copyText(for: item), forType: .string)
                copiedTodoId = item.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    if copiedTodoId == item.id { copiedTodoId = nil }
                }
            }
        )
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("todoListSpace"))
        } action: { frame in
            if draggingTodoId == nil && draggingProjectKey == nil {
                cardFrameCache.frames[item.id] = frame
            }
        }
        .offset(y: visualOffsetForCard(item.id))
        .transaction { tx in
            if isDraggingThis {
                tx.animation = nil
            }
        }
        .animation(
            draggingTodoId != nil && !isDraggingThis
                ? .interactiveSpring(response: 0.22, dampingFraction: 0.86)
                : nil,
            value: cardTargetIdx
        )
        .scaleEffect(isDraggingThis ? 1.015 : 1.0)
        .zIndex((isDraggingThis || isSettlingThis) ? 100 : (isExternalStepSource ? 105 : 0))
    }

    // MARK: - 1. Project Filter Bar + 1-Click Undo + Optional AI Filter + RPG Pill

    private func recentProjectsBar(
        cachedRecentProjects: [RecentProject],
        projectCounts: [String: Int],
        harnessCounts: (all: Int, claude: Int, agy: Int, codex: Int, manual: Int)
    ) -> some View {
        HStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    projectChip(
                        displayTitle: "全部",
                        fullName: "全部",
                        count: todoStore.pendingCount,
                        isSelected: selectedProjectFilter == nil,
                        path: nil
                    ) {
                        selectedProjectFilter = nil
                        draftProject = ""
                    }

                    let globalCnt = projectCounts[RecentProjectsStore.globalPlanName.lowercased(), default: 0]
                    let isGlobalSelected = selectedProjectFilter?.caseInsensitiveCompare(RecentProjectsStore.globalPlanName) == .orderedSame
                    projectChip(
                        displayTitle: RecentProjectsStore.globalPlanName,
                        fullName: RecentProjectsStore.globalPlanName,
                        count: globalCnt,
                        isSelected: isGlobalSelected,
                        path: nil
                    ) {
                        if isGlobalSelected {
                            selectedProjectFilter = nil
                            draftProject = ""
                        } else {
                            selectedProjectFilter = RecentProjectsStore.globalPlanName
                            draftProject = RecentProjectsStore.globalPlanName
                        }
                    }

                    ForEach(cachedRecentProjects) { proj in
                        let cnt = projectCounts[proj.name.lowercased(), default: 0]
                        let isSelected = selectedProjectFilter?.caseInsensitiveCompare(proj.name) == .orderedSame
                        projectChip(
                            displayTitle: shortProjectLabel(proj.name),
                            fullName: proj.name,
                            count: cnt,
                            isSelected: isSelected,
                            path: proj.path
                        ) {
                            if isSelected {
                                selectedProjectFilter = nil
                                draftProject = ""
                            } else {
                                selectedProjectFilter = proj.name
                                draftProject = proj.name
                                projectsStore.recordUsage(projectName: proj.name)
                            }
                        }
                    }

                    if isAddingProject {
                        HStack(spacing: 4) {
                            TextField("项目名", text: $newProjectName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11))
                                .foregroundColor(.white)
                                .frame(width: 78)
                                .onSubmit { commitNewProject() }

                            Button {
                                commitNewProject()
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundColor(TerminalColors.green)
                            }
                            .buttonStyle(.plain)

                            Button {
                                isAddingProject = false
                                newProjectName = ""
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.white.opacity(0.45))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Capsule())
                    } else {
                        Button {
                            isAddingProject = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white.opacity(0.6))
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 4.5)
                                .background(Color.white.opacity(0.08))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("添加自定义项目")
                    }
                }
            }

            if todoStore.canUndo {
                Button {
                    _ = todoStore.undo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.09))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("撤回上一步 (⌘Z)")
            }

            if selectedHarnessFilter != .all {
                Button {
                    selectedHarnessFilter = .all
                } label: {
                    HStack(spacing: 3) {
                        Text(selectedHarnessFilter.label)
                            .font(.system(size: 9.5, weight: .bold))
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5, weight: .bold))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(TerminalColors.amber)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("点击清除执行者筛选，恢复查看全部")
            } else {
                Menu {
                    Section("按执行工具筛选列表") {
                        Button("全部 (\(harnessCounts.all))") { selectedHarnessFilter = .all }
                        Divider()
                        Button("只看 Claude (\(harnessCounts.claude))") { selectedHarnessFilter = .harness(.claudeCode) }
                        Button("只看 AGY (\(harnessCounts.agy))") { selectedHarnessFilter = .harness(.antigravity) }
                        Button("只看 Codex (\(harnessCounts.codex))") { selectedHarnessFilter = .harness(.codex) }
                        Button("只看 自己 (\(harnessCounts.manual))") { selectedHarnessFilter = .manualSelf }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11.5))
                        .foregroundColor(.white.opacity(0.48))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.07))
                        .clipShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("按执行者筛选列表")
            }

            RewardStatusMusicPill()
        }
    }

    private func commitNewProject() {
        let trimmed = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            projectsStore.addProject(name: trimmed)
            draftProject = trimmed
            selectedProjectFilter = trimmed
        }
        newProjectName = ""
        isAddingProject = false
    }

    private func shortProjectLabel(_ name: String) -> String {
        if name.count <= 16 { return name }
        return String(name.prefix(14)) + "…"
    }

    private func projectChip(
        displayTitle: String,
        fullName: String,
        count: Int,
        isSelected: Bool,
        path: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(displayTitle)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(isSelected ? .black.opacity(0.65) : .white.opacity(0.42))
                }
            }
            .foregroundColor(isSelected ? .black : .white.opacity(0.72))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(isSelected ? Color.white.opacity(0.92) : Color.white.opacity(0.08))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(path ?? fullName)
        .contextMenu {
            if let path, !path.isEmpty {
                Button("在 Finder 中打开") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
                }
            }
            if fullName != "全部" && fullName != RecentProjectsStore.globalPlanName {
                Button("隐藏项目「\(fullName)」", role: .destructive) {
                    projectsStore.hideProject(name: fullName)
                    if selectedProjectFilter?.caseInsensitiveCompare(fullName) == .orderedSame {
                        selectedProjectFilter = nil
                    }
                }
            }
        }
    }

    // MARK: - 2. 3-Tier Composer: 新建标题 -> 题目下的主任务（排最后） -> 自动缩进的串/并行小任务！

    private func shortComposerProjectLabel(_ name: String) -> String {
        if name.count <= 12 { return name }
        return String(name.prefix(11)) + "…"
    }

    private func draftAssigneePill(title: String, color: Color, value: AgentHarness?) -> some View {
        let isSelected = draftHarness == value
        return Button {
            TaskHaptics.toggleFold()
            draftHarness = value
        } label: {
            HStack(spacing: 3) {
                Circle()
                    .fill(isSelected ? .black.opacity(0.65) : color)
                    .frame(width: 4.5, height: 4.5)
                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
            }
            .foregroundColor(isSelected ? .black : .white.opacity(0.68))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(isSelected ? color.opacity(0.92) : Color.white.opacity(0.06))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("新建标题归属给「\(title)」")
    }

    private var nonEmptyDraftStepCount: Int {
        draftSteps.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    private var canSubmitComposer: Bool {
        !newTodoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || nonEmptyDraftStepCount > 0
    }

    private func draftSubtreeEndIndex(at startIdx: Int) -> Int {
        guard startIdx >= 0 && startIdx < draftSteps.count else { return startIdx }
        let base = draftSteps[startIdx].indentLevel
        var end = startIdx
        while end + 1 < draftSteps.count && draftSteps[end + 1].indentLevel > base {
            end += 1
        }
        return end
    }

    /// 标题添加主任务：默认排在最后一个（`indentLevel = 0`）
    private func appendDraftMainTask() {
        let step = ComposerDraftStep(title: "", indentLevel: 0, relation: .parallel)
        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
            draftSteps.append(step)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            composerFocus = .step(step.id)
        }
    }

    /// 在第 `parentIdx` 个主任务或子任务下添加「并行 / 串行」小任务：自动缩进（`parent.indentLevel + 1`），排在该父任务子树末尾！
    private func appendIndentedDraftChild(under parentIdx: Int, relation: StepRelation) {
        guard parentIdx >= 0 && parentIdx < draftSteps.count else { return }
        let childLevel = min(draftSteps[parentIdx].indentLevel + 1, PersonalSubtask.maxIndentLevel)
        let insertAt = draftSubtreeEndIndex(at: parentIdx) + 1
        let child = ComposerDraftStep(title: "", indentLevel: childLevel, relation: relation)
        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
            draftSteps.insert(child, at: insertAt)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            composerFocus = .step(child.id)
        }
    }

    private func expandParsedPlanIntoBuilder(_ plan: ParsedTaskPlan) {
        let effectiveKind = overrideDraftPlanKind
        TaskHaptics.toggleFold()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            newTodoText = plan.mainTitle
            draftSteps = plan.steps.map {
                ComposerDraftStep(title: $0.title, indentLevel: 1, relation: effectiveKind ?? $0.relation)
            }
            disableAutoSplitForDraft = false
            overrideDraftPlanKind = nil
        }
        if let lastId = draftSteps.last?.id {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                composerFocus = .step(lastId)
            }
        }
    }

    private func quickAddComposer(cachedRecentProjects: [RecentProject]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // Top Toolbar: Project Selector + Executor Pills + One-Click [+ 主任务]
            HStack(spacing: 5) {
                Menu {
                    Button(RecentProjectsStore.globalPlanName) {
                        draftProject = ""
                    }
                    if !cachedRecentProjects.isEmpty {
                        Divider()
                        ForEach(cachedRecentProjects) { proj in
                            Button(proj.name) {
                                draftProject = proj.name
                                projectsStore.recordUsage(projectName: proj.name)
                            }
                        }
                    }
                    Divider()
                    Button("+ 新建项目…") {
                        isAddingProject = true
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: effectiveDraftProject == RecentProjectsStore.globalPlanName ? "globe" : "folder.fill")
                            .font(.system(size: 9.5))
                            .foregroundColor(.white.opacity(0.65))
                        Text(shortComposerProjectLabel(effectiveDraftProject))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.42))
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        draftAssigneePill(title: "Claude", color: AgentHarness.claudeCode.accentColor, value: .claudeCode)
                        draftAssigneePill(title: "AGY", color: AgentHarness.antigravity.accentColor, value: .antigravity)
                        draftAssigneePill(title: "Codex", color: AgentHarness.codex.accentColor, value: .codex)
                        draftAssigneePill(title: "自己", color: Color.white.opacity(0.85), value: nil)
                    }
                }

                Spacer(minLength: 2)

                let hasDraftNote = !draftTopicNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button {
                    TaskHaptics.toggleFold()
                    if showDraftTopicNote {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        showDraftTopicNote = false
                    } else {
                        showDraftTopicNote = true
                        if !hasDraftNote {
                            draftTopicNoteFocusToken &+= 1
                        }
                    }
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: "note.text")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text("备注")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundColor((showDraftTopicNote || hasDraftNote) ? TerminalColors.amber : .white.opacity(0.75))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((showDraftTopicNote || hasDraftNote) ? TerminalColors.amber.opacity(0.14) : Color.white.opacity(0.08))
                    .overlay(
                        Capsule().strokeBorder(
                            (showDraftTopicNote || hasDraftNote) ? TerminalColors.amber.opacity(0.35) : Color.white.opacity(0.16),
                            lineWidth: 0.7
                        )
                    )
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("展开/收起新主题备注（随时输入，可自由拉伸高度）")

                Button {
                    TaskHaptics.toggleFold()
                    appendDraftMainTask()
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: "plus")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("主任务")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.11))
                    .overlay(
                        Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
                    )
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("在此新标题末尾添加主任务（主任务右侧可继续点 +并行 / +串行 自动缩进添加小任务）")
            }

            // Primary 标题 Input Row
            HStack(spacing: 6) {
                let isMainFocused = (composerFocus == .mainTitle)
                TextField(
                    draftSteps.isEmpty
                        ? "输入新标题（题目），回车直接创建（按 Tab 或点上方「+主任务」添加下属任务）…"
                        : "输入标题（题目名称）…",
                    text: $newTodoText
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: draftSteps.isEmpty ? .regular : .semibold))
                .foregroundColor(.white)
                .focused($composerFocus, equals: .mainTitle)
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .background(Color.white.opacity(isMainFocused ? 0.11 : 0.075))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.white.opacity(isMainFocused ? 0.24 : 0.08), lineWidth: 0.75)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onSubmit {
                    if draftSteps.isEmpty {
                        submitNewTodo()
                    } else if let firstStep = draftSteps.first {
                        composerFocus = .step(firstStep.id)
                    }
                }
                .onChange(of: newTodoText) { _, newValue in
                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        disableAutoSplitForDraft = false
                        overrideDraftPlanKind = nil
                    }
                }

                if draftSteps.isEmpty {
                    Button {
                        submitNewTodo()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.black)
                            .frame(width: 29, height: 29)
                            .background(
                                canSubmitComposer
                                    ? Color.white.opacity(0.92)
                                    : Color.white.opacity(0.24)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmitComposer)
                    .help("创建标题 (Enter)")
                }
            }

            // Stretchable & collapsible draft topic note box (zero impact on Enter/Tab task creation)
            SmoothAccordion(isExpanded: showDraftTopicNote) {
                ExpandableNoteBox(
                    placeholder: "填写新主题备注（可选 · Shift+回车换行）…",
                    committedNotes: draftTopicNote,
                    autoFocusToken: draftTopicNoteFocusToken,
                    onCommitChange: { updated in
                        draftTopicNote = updated
                    },
                    onCollapse: {
                        showDraftTopicNote = false
                    }
                )
            }

            // 3-Tier Visual Task Builder Tray (主任务 at level 0 -> +并行/+串行 auto-indents to level >= 1 小任务!)
            if !draftSteps.isEmpty {
                composerStepBuilderTray
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if let plan = effectiveMainParsedPlan, !disableAutoSplitForDraft {
                smartAutoSplitPreviewStrip(plan)
            }
        }
        .padding(8)
        .background(Color.white.opacity(0.042))
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(Color.white.opacity(draftSteps.isEmpty ? 0.06 : 0.13), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    @ViewBuilder
    private var composerStepBuilderTray: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(draftSteps.enumerated()), id: \.element.id) { idx, step in
                let isIndentedSub = step.indentLevel >= 1
                let tint: Color = isIndentedSub
                    ? (step.relation == .serial ? TerminalColors.amber : TerminalColors.blue)
                    : Color.white
                let isStepFocused = (composerFocus == .step(step.id))

                HStack(spacing: 5) {
                    if isIndentedSub {
                        // 只有小任务（indentLevel >= 1）才显示 ∥并行 / ↳串行 胶囊！
                        Button {
                            TaskHaptics.toggleFold()
                            withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                                draftSteps[idx].relation = (draftSteps[idx].relation == .serial) ? .parallel : .serial
                            }
                            composerFocus = .step(step.id)
                        } label: {
                            HStack(spacing: 2) {
                                Text(step.relation.symbol)
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                Text(step.relation.label)
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundColor(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(tint)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("点击或按 Tab 切换「↳ 串行」与「∥ 并行」（Shift+Tab 减少缩进）")
                    } else {
                        Image(systemName: "circle")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.48))
                    }

                    TextField(
                        isIndentedSub
                            ? "\(step.relation.label)小任务（回车连加同级小任务，空行回车完成创建）…"
                            : "题目下的主任务（回车连加主任务，点右侧 +并行/+串行 加缩进小任务）…",
                        text: Binding(
                            get: { idx < draftSteps.count ? draftSteps[idx].title : "" },
                            set: { val in
                                if idx < draftSteps.count {
                                    draftSteps[idx].title = val
                                }
                            }
                        )
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: isIndentedSub ? 11.5 : 12, weight: isIndentedSub ? .regular : .medium))
                    .foregroundColor(.white)
                    .focused($composerFocus, equals: .step(step.id))
                    .onSubmit {
                        handleDraftStepReturn(at: idx)
                    }

                    // 无论是主任务还是子任务，右侧都支持「+并行」「+串行」自动缩进添加下级小任务！
                    if step.indentLevel < PersonalSubtask.maxIndentLevel {
                        Button {
                            TaskHaptics.toggleFold()
                            appendIndentedDraftChild(under: idx, relation: .parallel)
                        } label: {
                            Text("+并行")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(TerminalColors.blue)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(TerminalColors.blue.opacity(0.14))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("在此任务下添加并行小任务（自动缩进）")

                        Button {
                            TaskHaptics.toggleFold()
                            appendIndentedDraftChild(under: idx, relation: .serial)
                        } label: {
                            Text("+串行")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(TerminalColors.amber)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(TerminalColors.amber.opacity(0.14))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("在此任务下添加串行小任务（自动缩进）")
                    }

                    Button {
                        removeDraftStep(at: idx)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.42))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .help("移除此项")
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4.5)
                .background(Color.white.opacity(isStepFocused ? 0.085 : 0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(tint.opacity(isStepFocused ? (isIndentedSub ? 0.45 : 0.28) : 0.14), lineWidth: 0.75)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .padding(.leading, 8 + CGFloat(step.indentLevel) * 18)
            }

            // Builder Footer Controls
            HStack(spacing: 6) {
                Button {
                    TaskHaptics.toggleFold()
                    appendDraftMainTask()
                } label: {
                    Text("+ 添加主任务")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                Button("收起") {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        draftSteps.removeAll()
                    }
                    composerFocus = .mainTitle
                }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.45))

                Button {
                    submitNewTodo()
                } label: {
                    HStack(spacing: 3) {
                        Text(nonEmptyDraftStepCount > 0 ? "创建标题与 \(nonEmptyDraftStepCount) 项任务" : "创建标题")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("↵")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(canSubmitComposer ? Color.white.opacity(0.94) : Color.white.opacity(0.28))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmitComposer)
            }
            .padding(.leading, 8)
            .padding(.top, 2)
        }
    }

    private func handleDraftStepReturn(at idx: Int) {
        guard idx < draftSteps.count else { return }
        let trimmed = draftSteps[idx].title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if canSubmitComposer {
                submitNewTodo()
            } else {
                removeDraftStep(at: idx)
            }
            return
        }
        let cur = draftSteps[idx]
        let nextStep = ComposerDraftStep(title: "", indentLevel: cur.indentLevel, relation: cur.relation)
        let insertAt = cur.indentLevel == 0 ? draftSteps.count : (draftSubtreeEndIndex(at: idx) + 1)
        withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
            draftSteps.insert(nextStep, at: insertAt)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            composerFocus = .step(nextStep.id)
        }
    }

    private func removeDraftStep(at idx: Int) {
        guard idx < draftSteps.count else { return }
        let removedLevel = draftSteps[idx].indentLevel
        withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
            _ = draftSteps.remove(at: idx)
            var k = idx
            while k < draftSteps.count && draftSteps[k].indentLevel > removedLevel {
                draftSteps[k].indentLevel = max(0, draftSteps[k].indentLevel - 1)
                k += 1
            }
        }
        if draftSteps.isEmpty {
            composerFocus = .mainTitle
        } else {
            let focusIdx = max(0, min(idx - 1, draftSteps.count - 1))
            composerFocus = .step(draftSteps[focusIdx].id)
        }
    }

    @ViewBuilder
    private func smartAutoSplitPreviewStrip(_ plan: ParsedTaskPlan) -> some View {
        let effectiveKind = overrideDraftPlanKind ?? plan.primaryKind
        let tint: Color = effectiveKind == .serial ? TerminalColors.amber : TerminalColors.blue

        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)

            Text("可拆为标题「\(plan.mainTitle)」+ \(plan.steps.count) 条\(effectiveKind.label)小任务")
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.68))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                expandParsedPlanIntoBuilder(plan)
            } label: {
                Text("展开编辑")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(tint)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(tint.opacity(0.15))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            if plan.isExplicitSyntax {
                Button("单条标题") {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        disableAutoSplitForDraft = true
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5))
                .foregroundColor(.white.opacity(0.42))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private var effectiveMainParsedPlan: ParsedTaskPlan? {
        TaskIntentParser.parseMainInput(newTodoText)
    }

    private func installTopComposerKeyMonitor() {
        removeTopComposerKeyMonitor()
        topComposerKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.hasMarkedText() {
                return event
            }

            // ⌘ + Return (36): immediately submit from any composer field!
            if event.keyCode == 36 && event.modifierFlags.contains(.command) {
                if canSubmitComposer {
                    DispatchQueue.main.async {
                        submitNewTodo()
                    }
                    return nil
                }
            }

            // Tab (48):
            // - In 标题 input: appends a level-0 主任务 row!
            // - In a draft row:
            //     • Shift+Tab: outdents by 1 level (level 1 -> level 0 主任务)
            //     • Tab on level-0 主任务 (when idx > 0): auto-indents into level-1 小任务!
            //     • Tab on level >= 1 小任务: toggles ∥并行 <-> ↳串行!
            if event.keyCode == 48 {
                let isShift = event.modifierFlags.contains(.shift)
                DispatchQueue.main.async {
                    if case .step(let stepId) = composerFocus,
                       let idx = draftSteps.firstIndex(where: { $0.id == stepId }) {
                        TaskHaptics.toggleFold()
                        withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                            if isShift {
                                draftSteps[idx].indentLevel = max(0, draftSteps[idx].indentLevel - 1)
                            } else if draftSteps[idx].indentLevel == 0 {
                                let prevLevel = idx > 0 ? draftSteps[idx - 1].indentLevel : 0
                                draftSteps[idx].indentLevel = min(prevLevel + 1, PersonalSubtask.maxIndentLevel)
                            } else {
                                draftSteps[idx].relation = (draftSteps[idx].relation == .serial) ? .parallel : .serial
                            }
                        }
                    } else if composerFocus == .mainTitle && !isShift {
                        TaskHaptics.toggleFold()
                        appendDraftMainTask()
                    }
                }
                return nil
            }

            if event.keyCode == 36 && event.modifierFlags.contains(.shift) && draftSteps.isEmpty {
                if !newTodoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DispatchQueue.main.async {
                        submitNewTodo(forceSingle: true)
                    }
                    return nil
                }
            }

            if event.keyCode == 53 && !draftSteps.isEmpty && nonEmptyDraftStepCount == 0 {
                DispatchQueue.main.async {
                    withAnimation(.spring(response: 0.20, dampingFraction: 0.88)) {
                        draftSteps.removeAll()
                    }
                    composerFocus = .mainTitle
                }
                return nil
            }

            return event
        }
    }

    private func removeTopComposerKeyMonitor() {
        if let monitor = topComposerKeyMonitor {
            NSEvent.removeMonitor(monitor)
            topComposerKeyMonitor = nil
        }
    }

    private func submitNewTodo(forceSingle: Bool = false) {
        var rawMain = newTodoText.trimmingCharacters(in: .whitespacesAndNewlines)
        var validSteps = draftSteps
            .map {
                ComposerDraftStep(
                    id: $0.id,
                    title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    indentLevel: $0.indentLevel,
                    relation: $0.relation
                )
            }
            .filter { !$0.title.isEmpty }

        if rawMain.isEmpty, let first = validSteps.first {
            rawMain = first.title
            validSteps.removeFirst()
        }
        guard !rawMain.isEmpty else { return }

        var targetProject = effectiveDraftProject
        var bodyText = rawMain
        if rawMain.hasPrefix("@") {
            let parts = rawMain.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2 {
                targetProject = String(parts[0].dropFirst())
                bodyText = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let matchedProj = recentProjects.first {
            $0.name.caseInsensitiveCompare(targetProject) == .orderedSame
        }
        let normalizedDraftNote = draftTopicNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : draftTopicNote

        // Path A: Built visually in the 3-tier builder tray!
        if !validSteps.isEmpty {
            var prevLevel = 0
            let builtSubtasks: [PersonalSubtask] = validSteps.enumerated().map { i, s in
                let maxAllowed = i == 0 ? 1 : min(prevLevel + 1, PersonalSubtask.maxIndentLevel)
                let clampedLevel = max(0, min(s.indentLevel, maxAllowed))
                prevLevel = clampedLevel
                return PersonalSubtask(
                    title: s.title,
                    isCompleted: false,
                    harness: nil,
                    relation: s.relation,
                    indentLevel: clampedLevel
                )
            }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                if let created = todoStore.add(
                    rawTitle: bodyText,
                    defaultProject: targetProject,
                    projectPath: matchedProj?.path,
                    notes: normalizedDraftNote,
                    sourceHarness: draftHarness,
                    initialSubtasks: builtSubtasks
                ) {
                    projectsStore.recordUsage(projectName: created.projectName)
                    newTodoText = ""
                    draftTopicNote = ""
                    showDraftTopicNote = false
                    draftSteps.removeAll()
                    disableAutoSplitForDraft = false
                    overrideDraftPlanKind = nil
                    composerFocus = .mainTitle
                }
            }
            return
        }

        // Path B: Explicit arrow/parallel shorthand (`->`, `||`, `标题：A + B`) -> auto-indented level-1 小任务 under 标题
        if !forceSingle,
           !disableAutoSplitForDraft,
           let plan = TaskIntentParser.parseMainInput(bodyText),
           plan.isExplicitSyntax {
            let subtasks: [PersonalSubtask] = plan.steps.map { step in
                let relation = overrideDraftPlanKind ?? step.relation
                return PersonalSubtask(
                    title: step.title,
                    isCompleted: false,
                    harness: nil,
                    relation: relation,
                    indentLevel: 1
                )
            }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                if let created = todoStore.add(
                    rawTitle: plan.mainTitle,
                    defaultProject: targetProject,
                    projectPath: matchedProj?.path,
                    notes: normalizedDraftNote,
                    sourceHarness: draftHarness,
                    initialSubtasks: subtasks
                ) {
                    projectsStore.recordUsage(projectName: created.projectName)
                    newTodoText = ""
                    draftTopicNote = ""
                    showDraftTopicNote = false
                    disableAutoSplitForDraft = false
                    overrideDraftPlanKind = nil
                }
            }
            return
        }

        // Path C: Clean standalone 标题
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            if let created = todoStore.add(
                rawTitle: bodyText,
                defaultProject: targetProject,
                projectPath: matchedProj?.path,
                notes: normalizedDraftNote,
                sourceHarness: draftHarness
            ) {
                projectsStore.recordUsage(projectName: created.projectName)
                newTodoText = ""
                draftTopicNote = ""
                showDraftTopicNote = false
                disableAutoSplitForDraft = false
                overrideDraftPlanKind = nil
            }
        }
    }

    private func copyText(for item: PersonalTodoItem) -> String {
        var lines = [item.title]
        let cleanTopicNotes = item.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTopicNotes.isEmpty {
            for noteLine in cleanTopicNotes.components(separatedBy: .newlines) {
                lines.append("  > \(noteLine)")
            }
        }
        for sub in item.subtasks {
            let pad = String(repeating: "  ", count: sub.indentLevel + 1)
            let marker = sub.indentLevel >= 1 ? "\(sub.relation.symbol) " : "- "
            lines.append("\(pad)\(marker)\(sub.isCompleted ? "[x]" : "[ ]") \(sub.title)")
            let cleanSubNotes = sub.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanSubNotes.isEmpty {
                let notePad = String(repeating: "  ", count: sub.indentLevel + 2)
                for noteLine in cleanSubNotes.components(separatedBy: .newlines) {
                    lines.append("\(notePad)> \(noteLine)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Completed Section

    private func completedSection(cachedRecentProjects: [RecentProject]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    TaskHaptics.toggleFold()
                    showCompleted.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(showCompleted ? 0 : -90))
                            .animation(.spring(response: 0.26, dampingFraction: 0.88), value: showCompleted)
                        Text("已完成 (\(filteredCompleted.count))")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(.white.opacity(0.4))
                }
                .buttonStyle(.plain)

                Spacer()

                if showCompleted {
                    Button("清空") {
                        todoStore.clearCompleted()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.35))
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            SmoothAccordion(isExpanded: showCompleted) {
                VStack(spacing: 3) {
                    ForEach(filteredCompleted) { item in
                        TodoRow(
                            item: item,
                            todoStore: todoStore,
                            recentProjects: cachedRecentProjects,
                            isCopied: copiedTodoId == item.id,
                            showProjectBadge: selectedProjectFilter == nil,
                            isExpanded: Binding(
                                get: { expandedTodoId == item.id },
                                set: { open in
                                    if open {
                                        expandedTodoId = item.id
                                    } else if expandedTodoId == item.id {
                                        expandedTodoId = nil
                                    }
                                }
                            ),
                            isTopicNotesOpen: topicNotesOpenBinding(for: item),
                            onFocusTopicTap: {
                                handleTopicFocusTap(item)
                            },
                            isTreeCollapsed: Binding(
                                get: { collapsedTodoIds.contains(item.id) },
                                set: { collapsed in
                                    if collapsed {
                                        collapsedTodoIds.insert(item.id)
                                    } else {
                                        collapsedTodoIds.remove(item.id)
                                    }
                                }
                            ),
                            onCopy: {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(copyText(for: item), forType: .string)
                                copiedTodoId = item.id
                            }
                        )
                    }
                }
                .padding(.top, 3)
            }
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text("当前暂无待办标题 ✨")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.5))
            Text("上方输入新建标题 · 标题下加主任务 · 主任务/子任务下点「+并行 / +串行」自动缩进")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.3))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Project Group Header

private struct ProjectGroupHeader: View {
    let title: String
    let count: Int
    let isGlobal: Bool
    let isCollapsed: Bool
    let isDraggingSection: Bool
    let detachBannerText: String?
    let canMoveUp: Bool
    let canMoveDown: Bool
    let suppressTap: Bool
    let onToggleCollapse: () -> Void
    let onQuickAddHere: () -> Void
    let onFilterProject: () -> Void
    let onMoveToTop: () -> Void
    let onMoveStep: (Int) -> Void
    let onHeaderDragChanged: (CGFloat, CGFloat) -> Void
    let onHeaderDragEnded: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.32))
                    .frame(width: 9)
                    .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                    .animation(.spring(response: 0.26, dampingFraction: 0.88), value: isCollapsed)

                Image(systemName: isGlobal ? "globe" : "folder.fill")
                    .font(.system(size: 10))
                    .foregroundColor((isDraggingSection || detachBannerText != nil) ? TerminalColors.amber : (isGlobal ? .white.opacity(0.45) : .white.opacity(0.6)))

                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor((isDraggingSection || detachBannerText != nil) ? TerminalColors.amber : .white.opacity(0.84))
                    .lineLimit(1)

                Text("\(count)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.white.opacity(0.065))
                    .clipShape(Capsule())
            }

            Spacer(minLength: 4)

            if let banner = detachBannerText {
                Text(banner)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(TerminalColors.amber)
                    .clipShape(Capsule())
            } else if isHovered && !isDraggingSection {
                Button(action: onQuickAddHere) {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.7))
                        .frame(width: 18, height: 18)
                        .background(Color.white.opacity(0.09))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("在「\(title)」下新建标题")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(isHovered && !isDraggingSection ? Color.white.opacity(0.032) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !suppressTap && !isDraggingSection else { return }
            onToggleCollapse()
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named("todoListSpace"))
                .onChanged { value in
                    onHeaderDragChanged(value.location.y, value.startLocation.y)
                }
                .onEnded { _ in
                    onHeaderDragEnded()
                }
        )
        .onHover { hovering in
            if hovering {
                guard !ScrollActivityTracker.shared.isScrolling else { return }
                if !isHovered { isHovered = true }
            } else if isHovered {
                isHovered = false
            }
        }
        .contextMenu {
            if canMoveUp {
                Button("移到最前") { onMoveToTop() }
                Button("上移分组") { onMoveStep(-1) }
            }
            if canMoveDown {
                Button("下移分组") { onMoveStep(1) }
            }
            if canMoveUp || canMoveDown {
                Divider()
            }
            Button("只看「\(title)」") { onFilterProject() }
            Button("在「\(title)」下新建标题") { onQuickAddHere() }
            Button(isCollapsed ? "展开分组" : "收起分组") { onToggleCollapse() }
        }
    }
}

// MARK: - 60fps Edge Auto-Scroller

@MainActor
private final class ScrollViewAutoScroller: ObservableObject {
    weak var scrollView: NSScrollView?
    private var timer: Timer?
    private var onAutoScrollTick: ((CGFloat) -> Void)?

    func start(onTick: @escaping (CGFloat) -> Void) {
        stop()
        self.onAutoScrollTick = onTick
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.step()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        onAutoScrollTick = nil
    }

    private func step() {
        guard let sv = scrollView,
              let window = sv.window,
              let docView = sv.documentView else { return }

        let clipView = sv.contentView
        let mouseInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let mouseInScroll = sv.convert(mouseInWindow, from: nil)
        let svHeight = sv.bounds.height
        guard svHeight > 20 else { return }

        let distFromTop: CGFloat
        let distFromBottom: CGFloat
        if sv.isFlipped {
            distFromTop = mouseInScroll.y
            distFromBottom = svHeight - mouseInScroll.y
        } else {
            distFromTop = svHeight - mouseInScroll.y
            distFromBottom = mouseInScroll.y
        }

        let hotZone: CGFloat = 54
        var visualDeltaY: CGFloat = 0
        if distFromTop < hotZone {
            let ratio = min(1.0, max(0.0, (hotZone - distFromTop) / hotZone))
            visualDeltaY = -(3.5 + ratio * 11.5)
        } else if distFromBottom < hotZone {
            let ratio = min(1.0, max(0.0, (hotZone - distFromBottom) / hotZone))
            visualDeltaY = (3.5 + ratio * 11.5)
        }

        guard visualDeltaY != 0 else { return }

        let docHeight = docView.frame.height
        let visHeight = clipView.bounds.height
        let maxOriginY = max(0, docHeight - visHeight)
        guard maxOriginY > 0.5 else { return }

        let curOrigin = clipView.bounds.origin
        let signedDelta = docView.isFlipped ? visualDeltaY : -visualDeltaY
        let nextY = min(maxOriginY, max(0, curOrigin.y + signedDelta))
        guard abs(nextY - curOrigin.y) > 0.25 else { return }

        clipView.setBoundsOrigin(NSPoint(x: curOrigin.x, y: nextY))
        sv.reflectScrolledClipView(clipView)

        let mouseInDoc = docView.convert(mouseInWindow, from: nil)
        let topDownDocY = docView.isFlipped ? mouseInDoc.y : (docHeight - mouseInDoc.y)
        onAutoScrollTick?(topDownDocY)
    }
}

private struct ScrollViewFinder: NSViewRepresentable {
    let onFind: (NSScrollView) -> Void

    final class Coordinator {
        var didBind = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            if !coordinator.didBind, let sv = view.enclosingScrollView {
                coordinator.didBind = true
                onFind(sv)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard !context.coordinator.didBind else { return }
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            if !coordinator.didBind, let sv = nsView.enclosingScrollView {
                coordinator.didBind = true
                onFind(sv)
            }
        }
    }
}

// MARK: - Shared Reference-Counted ⌘Z / ⇧⌘Z Coordinator

@MainActor
private final class TodoKeyboardUndoCoordinator {
    static let shared = TodoKeyboardUndoCoordinator()

    private var activeCount = 0
    private var monitor: Any?

    private init() {}

    func retain() {
        activeCount += 1
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 6 else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods.contains(.command),
                  !mods.contains(.option),
                  !mods.contains(.control) else { return event }

            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView {
                if tv.hasMarkedText() { return event }
                let isRedo = mods.contains(.shift)
                let textCanHandle = isRedo
                    ? (tv.undoManager?.canRedo == true)
                    : (tv.undoManager?.canUndo == true)
                if textCanHandle {
                    return event
                }
            }

            let isRedo = mods.contains(.shift)
            DispatchQueue.main.async {
                if isRedo {
                    _ = TodoStore.shared.redo()
                } else {
                    _ = TodoStore.shared.undo()
                }
            }
            return nil
        }
    }

    func release() {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0, let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }
}

// MARK: - Compact In-Panel Due Reminder Strip

private struct DueReminderBannerStrip: View {
    @ObservedObject private var manager = TaskReminderManager.shared

    var body: some View {
        if !manager.activeAlerts.isEmpty {
            VStack(spacing: 5) {
                ForEach(manager.activeAlerts.prefix(2)) { alert in
                    HStack(spacing: 6) {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(TerminalColors.amber)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(alert.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.white.opacity(0.95))
                                .lineLimit(1)
                            Text("\(alert.projectName) · 定时提醒已到点")
                                .font(.system(size: 9.5))
                                .foregroundColor(TerminalColors.amber.opacity(0.85))
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Button("完成") {
                            manager.completeAlert(alert)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(TerminalColors.green)
                        .clipShape(Capsule())

                        Button("+10分") {
                            manager.snoozeAlert(alert, minutes: 10)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.11))
                        .clipShape(Capsule())

                        Button {
                            manager.dismissAlert(itemId: alert.itemId, subtaskId: alert.subtaskId)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(.white.opacity(0.45))
                                .frame(width: 16, height: 16)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(TerminalColors.amber.opacity(0.11))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(TerminalColors.amber.opacity(0.38), lineWidth: 0.8)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 7)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}
