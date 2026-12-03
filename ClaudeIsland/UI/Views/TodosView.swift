//
//  TodosView.swift
//  VibeNotchMulti
//
//  Primary Dynamic Island view: Recent real projects + Todos with AGY / Codex / Claude / Self selector
//

import AppKit
import SwiftUI

private enum TodoHarnessFilter: Hashable {
    case all
    case harness(AgentHarness)
    case manualSelf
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

    @State private var draftProject: String = ""
    @State private var draftHarness: AgentHarness? = .claudeCode
    @State private var newTodoText: String = ""
    @State private var disableAutoSplitForDraft: Bool = false
    @State private var overrideDraftPlanKind: StepRelation? = nil
    @FocusState private var isComposerFocused: Bool
    @State private var topComposerKeyMonitor: Any? = nil

    @State private var isAddingProject: Bool = false
    @State private var newProjectName: String = ""
    @State private var showCompleted: Bool = false
    @State private var copiedTodoId: String? = nil
    @State private var expandedTodoId: String? = nil
    @State private var collapsedTodoIds: Set<String> = []
    @State private var collapsedProjectKeys: Set<String> = []
    @State private var inlineProjectAddKey: String? = nil
    @State private var inlineProjectAddText: String = ""
    @FocusState private var isInlineProjectAddFocused: Bool

    // 120fps pure GPU-transform drag state (zero mid-drag mutations, zero PreferenceKey feedback loops!)
    @StateObject private var autoScroller = ScrollViewAutoScroller()

    @State private var draggingTodoId: String? = nil
    @State private var cardFrameCache = FrameCache()
    @State private var frozenCardIds: [String] = []
    @State private var frozenCardFrames: [CGRect] = []
    @State private var cardOriginIdx: Int = 0
    @State private var cardTargetIdx: Int = 0
    @State private var cardDragStartY: CGFloat = 0
    @State private var cardDragOffsetY: CGFloat = 0
    @State private var cardLastTransW: CGFloat = 0
    @State private var settlingCardId: String? = nil
    @State private var settlingCardOffsetY: CGFloat = 0
    @State private var nestTargetTodoId: String? = nil
    @State private var collapsedDropProjectKey: String? = nil

    // Cross-card subtask ownership transfer (drag a subtask out into another card or project header!)
    @State private var externalStepSourceTodoId: String? = nil
    @State private var externalStepId: String? = nil
    @State private var externalStepTargetTodoId: String? = nil
    @State private var externalStepTargetProjectKey: String? = nil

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
        // Also ensure any project that already has active todos is visible
        for item in todoStore.pendingItems {
            let key = item.projectName.lowercased()
            if key != RecentProjectsStore.globalPlanName.lowercased(), seen.insert(key).inserted {
                result.append(RecentProject(name: item.projectName, path: item.projectPath, lastActive: item.createdAt, isPinned: false))
            }
        }
        // Sort by user selection frequency first, then active todo count, then pinned, then recency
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

    /// Flat visual top-to-bottom order of all currently visible pending task thread cards
    private var visiblePendingOrder: [PersonalTodoItem] {
        if selectedProjectFilter == nil {
            return groupedPendingSections.flatMap { section in
                collapsedProjectKeys.contains(section.id) ? [] : section.items
            }
        }
        return filteredPending
    }

    private func visualOffsetForCard(_ id: String) -> CGFloat {
        if draggingTodoId == id {
            return cardDragOffsetY
        }
        if settlingCardId == id {
            return settlingCardOffsetY
        }
        guard draggingTodoId != nil,
              nestTargetTodoId == nil,
              collapsedDropProjectKey == nil,
              let itemIdx = frozenCardIds.firstIndex(of: id),
              cardOriginIdx < frozenCardFrames.count else { return 0 }
        let spacing: CGFloat = selectedProjectFilter == nil ? 2 : 3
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

    private func handleCardDragChanged(todoId: String, locationY: CGFloat, startLocationY: CGFloat, translationWidth: CGFloat) {
        if draggingTodoId == nil {
            let orderedIds = visiblePendingOrder.map(\.id)
            guard let originIdx = orderedIds.firstIndex(of: todoId) else { return }
            frozenCardIds = orderedIds
            frozenCardFrames = orderedIds.map { cardFrameCache.frames[$0] ?? .zero }
            cardOriginIdx = originIdx
            cardTargetIdx = originIdx
            cardDragStartY = startLocationY
            cardDragOffsetY = 0
            settlingCardId = nil
            settlingCardOffsetY = 0
            nestTargetTodoId = nil
            collapsedDropProjectKey = nil
            draggingTodoId = todoId
            autoScroller.start { docY in
                guard self.draggingTodoId == todoId else { return }
                self.updateCardDragPosition(todoId: todoId, locationY: docY, translationWidth: self.cardLastTransW)
            }
        }
        cardLastTransW = translationWidth
        updateCardDragPosition(todoId: todoId, locationY: locationY, translationWidth: translationWidth)
    }

    private func updateCardDragPosition(todoId: String, locationY: CGFloat, translationWidth: CGFloat) {
        let dy = locationY - cardDragStartY
        cardDragOffsetY = dy

        // 1. Dragging horizontally RIGHT (>= 28pt) over another task card -> nest INTO that task (folder-tree reparenting!)
        if translationWidth >= 28 {
            if let hitIdx = frozenCardIds.indices.first(where: { idx in
                let otherId = frozenCardIds[idx]
                guard otherId != todoId else { return false }
                let f = frozenCardFrames[idx]
                return locationY >= f.minY && locationY <= f.maxY
            }) {
                let targetId = frozenCardIds[hitIdx]
                if nestTargetTodoId != targetId {
                    nestTargetTodoId = targetId
                    collapsedDropProjectKey = nil
                }
                return
            }
        }
        if nestTargetTodoId != nil {
            nestTargetTodoId = nil
        }

        // 2. Dragging onto a collapsed project card -> move task into that project on drop
        if selectedProjectFilter == nil {
            if let collapsedSec = groupedPendingSections.first(where: { sec in
                guard collapsedProjectKeys.contains(sec.id), let f = sectionFrameCache.frames[sec.id] else { return false }
                return locationY >= f.minY && locationY <= f.maxY
            }) {
                if collapsedDropProjectKey != collapsedSec.id {
                    collapsedDropProjectKey = collapsedSec.id
                }
                return
            }
        }
        if collapsedDropProjectKey != nil {
            collapsedDropProjectKey = nil
        }

        // 3. Pure GPU-transform target index computation (zero store mutations mid-drag!)
        let nextIdx = DragReorderMath.computeTargetIndex(
            originIdx: cardOriginIdx,
            currentTargetIdx: cardTargetIdx,
            dragOffsetY: dy,
            frozenFrames: frozenCardFrames,
            maxOverlap: 48
        )
        if nextIdx != cardTargetIdx {
            cardTargetIdx = nextIdx
        }
    }

    private func handleCardDragEnded() {
        autoScroller.stop()
        guard let dragged = draggingTodoId else { return }
        let nestTarget = nestTargetTodoId
        let collapsedProjKey = collapsedDropProjectKey
        let originIdx = cardOriginIdx
        let targetIdx = cardTargetIdx
        let dy = cardDragOffsetY
        let frames = frozenCardFrames
        let ids = frozenCardIds

        if let nestTarget {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                draggingTodoId = nil
                nestTargetTodoId = nil
                collapsedDropProjectKey = nil
                cardDragOffsetY = 0
            }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                todoStore.nestMainItem(dragged, into: nestTarget)
            }
            return
        }

        if let collapsedProjKey,
           let section = groupedPendingSections.first(where: { $0.id == collapsedProjKey }) {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                draggingTodoId = nil
                nestTargetTodoId = nil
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
            nestTargetTodoId = nil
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

    private func handleStepExternalDragChanged(sourceTodoId: String, stepId: String, locationY: CGFloat?) {
        guard let locY = locationY else {
            if externalStepSourceTodoId == sourceTodoId {
                autoScroller.stop()
                withAnimation(.easeInOut(duration: 0.14)) {
                    externalStepSourceTodoId = nil
                    externalStepId = nil
                    externalStepTargetTodoId = nil
                    externalStepTargetProjectKey = nil
                }
            }
            return
        }
        if externalStepSourceTodoId != sourceTodoId || externalStepId != stepId {
            externalStepSourceTodoId = sourceTodoId
            externalStepId = stepId
            autoScroller.start { docY in
                guard self.externalStepSourceTodoId == sourceTodoId else { return }
                self.updateExternalStepTarget(sourceTodoId: sourceTodoId, locationY: docY)
            }
        }
        updateExternalStepTarget(sourceTodoId: sourceTodoId, locationY: locY)
    }

    private func updateExternalStepTarget(sourceTodoId: String, locationY locY: CGFloat) {
        // 1. Check if pointer is hovering over another task card -> transfer subtask into that card!
        if let targetCard = visiblePendingOrder.first(where: { other in
            guard other.id != sourceTodoId, let frame = cardFrameCache.frames[other.id] else { return false }
            return locY >= frame.minY && locY <= frame.maxY
        }) {
            if externalStepTargetTodoId != targetCard.id || externalStepTargetProjectKey != nil {
                withAnimation(.easeInOut(duration: 0.14)) {
                    externalStepTargetTodoId = targetCard.id
                    externalStepTargetProjectKey = nil
                }
            }
            return
        }

        // 2. Check if pointer is hovering over a project header area -> detach as standalone main task under that project!
        if selectedProjectFilter == nil,
           let targetSection = groupedPendingSections.first(where: { sec in
               guard let frame = sectionFrameCache.frames[sec.id] else { return false }
               return locY >= frame.minY && locY <= frame.minY + 34
           }) {
            if externalStepTargetProjectKey != targetSection.id || externalStepTargetTodoId != nil {
                withAnimation(.easeInOut(duration: 0.14)) {
                    externalStepTargetProjectKey = targetSection.id
                    externalStepTargetTodoId = nil
                }
            }
            return
        }

        if externalStepTargetTodoId != nil || externalStepTargetProjectKey != nil {
            withAnimation(.easeInOut(duration: 0.14)) {
                externalStepTargetTodoId = nil
                externalStepTargetProjectKey = nil
            }
        }
    }

    private func handleStepExternalDragEnded(sourceTodoId: String, stepId: String) {
        autoScroller.stop()
        let targetCardId = externalStepTargetTodoId
        let targetProjKey = externalStepTargetProjectKey
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            externalStepSourceTodoId = nil
            externalStepId = nil
            externalStepTargetTodoId = nil
            externalStepTargetProjectKey = nil
            if let targetCardId {
                todoStore.moveSubtask(stepId, from: sourceTodoId, to: targetCardId)
            } else if let targetProjKey,
                      let section = groupedPendingSections.first(where: { $0.id == targetProjKey }) {
                todoStore.detachSubtaskToMain(
                    stepId,
                    from: sourceTodoId,
                    toProjectName: section.projectName,
                    projectPath: section.projectPath
                )
            }
        }
    }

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
            // 1. Recent Real Projects Bar
            recentProjectsBar(cachedRecentProjects: cachedRecentProjects, projectCounts: counts.projectCounts)
                .padding(.horizontal, 10)
                .padding(.top, 5)
                .padding(.bottom, 6)

            // 2. Quick Add Composer (Responsive Project + AI Filter/Assign Bar + Smart Input)
            quickAddComposer(cachedRecentProjects: cachedRecentProjects, harnessCounts: counts.harnessCounts)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

            // 3. In-panel Due Reminder Strip (isolated subview; zero idle overhead when no alerts are due)
            DueReminderBannerStrip()

            Divider()
                .background(Color.white.opacity(0.08))

            // 4. Todo Items List (Grouped by project in "全部", flat when filtered to 1 project)
            if filteredPending.isEmpty && filteredCompleted.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: selectedProjectFilter == nil ? 8 : 3) {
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
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
        }
        .onAppear {
            projectsStore.refresh()
            TodoKeyboardUndoCoordinator.shared.retain()
        }
        .onDisappear {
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
        let headerBanner: String? = isDetachTarget ? "独立为主任务" : (isCollapsedDropTarget ? "移入此项目" : nil)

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
                VStack(spacing: 2) {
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

            TextField("在「\(section.projectName)」顶部添加任务，回车连加…", text: $inlineProjectAddText)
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
        guard !trimmed.isEmpty else { return }
        if !section.isGlobal {
            projectsStore.recordUsage(projectName: section.projectName)
        }
        if let plan = TaskIntentParser.parseMainInput(trimmed) {
            var currentLevel = 0
            let initialSubtasks: [PersonalSubtask] = plan.steps.map { draft in
                if draft.relation == .serial {
                    currentLevel = min(currentLevel + 1, 4)
                }
                return PersonalSubtask(title: draft.title, relation: draft.relation, indentLevel: currentLevel)
            }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                _ = todoStore.add(
                    rawTitle: plan.mainTitle,
                    defaultProject: section.projectName,
                    projectPath: section.projectPath,
                    sourceHarness: draftHarness,
                    initialSubtasks: initialSubtasks
                )
            }
        } else {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                _ = todoStore.add(
                    rawTitle: trimmed,
                    defaultProject: section.projectName,
                    projectPath: section.projectPath,
                    sourceHarness: draftHarness
                )
            }
        }
        inlineProjectAddText = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            isInlineProjectAddFocused = true
        }
    }

    private func pendingTodoRow(_ item: PersonalTodoItem, cachedRecentProjects: [RecentProject]) -> some View {
        let isDraggingThis = draggingTodoId == item.id
        let isSettlingThis = settlingCardId == item.id
        let isExternalStepSource = externalStepSourceTodoId == item.id
        let bannerText: String? = {
            if nestTargetTodoId == item.id { return "归入此任务" }
            if externalStepTargetTodoId == item.id { return "移入此任务" }
            return nil
        }()
        return TodoRow(
            item: item,
            todoStore: todoStore,
            recentProjects: cachedRecentProjects,
            isCopied: copiedTodoId == item.id,
            showProjectBadge: false,
            isDraggingCard: isDraggingThis,
            dropBannerText: bannerText,
            onCardDragChanged: { locY, startY, transW in
                handleCardDragChanged(todoId: item.id, locationY: locY, startLocationY: startY, translationWidth: transW)
            },
            onCardDragEnded: {
                handleCardDragEnded()
            },
            onStepExternalDragChanged: { stepId, locY in
                handleStepExternalDragChanged(sourceTodoId: item.id, stepId: stepId, locationY: locY)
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

    // MARK: - 1. Recent Real Projects Bar

    private func recentProjectsBar(cachedRecentProjects: [RecentProject], projectCounts: [String: Int]) -> some View {
        HStack(spacing: 6) {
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

                    // Inline add custom project button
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
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4.5)
                                .background(Color.white.opacity(0.08))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("添加自定义项目")
                    }
                }
            }

            // Permanently anchored compact RPG Level + Daily Streak + Trackpad Music Theme menu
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
        if name.count <= 18 { return name }
        return String(name.prefix(16)) + "…"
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

    // MARK: - 2. Quick Add Composer (Unified Project + AI Filter/Assign Bar + Smart Input)

    private var draftHarnessDisplayLabel: String {
        switch draftHarness {
        case .claudeCode: return "Claude"
        case .antigravity: return "AGY"
        case .codex: return "Codex"
        case nil: return "自己"
        }
    }

    private func shortComposerProjectLabel(_ name: String) -> String {
        if name.count <= 12 { return name }
        return String(name.prefix(11)) + "…"
    }

    private func countForFilter(_ filter: TodoHarnessFilter) -> Int {
        todoStore.pendingItems.filter { item in
            if let proj = selectedProjectFilter,
               item.projectName.caseInsensitiveCompare(proj) != .orderedSame {
                return false
            }
            switch filter {
            case .all: return true
            case .harness(let h): return item.sourceHarness == h
            case .manualSelf: return item.sourceHarness == nil
            }
        }.count
    }

    private func unifiedHarnessPill(
        title: String,
        color: Color,
        filter: TodoHarnessFilter,
        harnessValue: AgentHarness?,
        count: Int
    ) -> some View {
        let isFilterSelected = selectedHarnessFilter == filter
        let isDraftDefault: Bool = {
            guard filter != .all, selectedHarnessFilter == .all else { return false }
            return draftHarness == harnessValue
        }()

        let fillColor: Color = {
            if isFilterSelected {
                return filter == .all ? Color.white.opacity(0.9) : color.opacity(0.92)
            }
            if isDraftDefault {
                return color.opacity(0.15)
            }
            return Color.white.opacity(0.06)
        }()

        let borderColor: Color = {
            if isDraftDefault { return color.opacity(0.45) }
            return Color.clear
        }()

        let textColor: Color = {
            if isFilterSelected { return .black }
            if isDraftDefault { return .white.opacity(0.92) }
            return .white.opacity(0.62)
        }()

        return Button {
            selectedHarnessFilter = (isFilterSelected && filter != .all) ? .all : filter
            if filter != .all {
                draftHarness = harnessValue
            }
        } label: {
            HStack(spacing: 3.5) {
                if filter != .all {
                    Circle()
                        .fill(isFilterSelected ? Color.black.opacity(0.55) : color)
                        .frame(width: 4.5, height: 4.5)
                }
                Text(title)
                    .font(.system(size: 10.5, weight: (isFilterSelected || isDraftDefault) ? .semibold : .medium))
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(isFilterSelected ? .black.opacity(0.62) : .white.opacity(0.4))
                }
            }
            .foregroundColor(textColor)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(fillColor)
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 0.8)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(filter == .all ? "查看全部待办" : "点击筛选并设为新建归属「\(title)」（右键仅设为新建默认）")
        .contextMenu {
            if filter != .all {
                Button("仅设为新建默认「\(title)」（不筛选）") {
                    draftHarness = harnessValue
                    selectedHarnessFilter = .all
                }
                Button("只看「\(title)」待办") {
                    draftHarness = harnessValue
                    selectedHarnessFilter = filter
                }
            }
        }
    }

    private func quickAddComposer(
        cachedRecentProjects: [RecentProject],
        harnessCounts: (all: Int, claude: Int, agy: Int, codex: Int, manual: Int)
    ) -> some View {
        VStack(spacing: 6.5) {
            // Unified Selector Line: Project dropdown + Responsive Scrollable AI Filter/Assign Pills
            HStack(spacing: 6) {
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
                    HStack(spacing: 4) {
                        Image(systemName: effectiveDraftProject == RecentProjectsStore.globalPlanName ? "globe" : "folder")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.6))
                        Text(shortComposerProjectLabel(effectiveDraftProject))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                // Horizontally scrollable AI pill strip stays clean even in a narrow 390px Desktop Floating Window
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3.5) {
                        Spacer(minLength: 0)
                        unifiedHarnessPill(title: "全部", color: .white, filter: .all, harnessValue: nil, count: harnessCounts.all)
                        unifiedHarnessPill(title: "Claude", color: AgentHarness.claudeCode.accentColor, filter: .harness(.claudeCode), harnessValue: .claudeCode, count: harnessCounts.claude)
                        unifiedHarnessPill(title: "AGY", color: AgentHarness.antigravity.accentColor, filter: .harness(.antigravity), harnessValue: .antigravity, count: harnessCounts.agy)
                        unifiedHarnessPill(title: "Codex", color: AgentHarness.codex.accentColor, filter: .harness(.codex), harnessValue: .codex, count: harnessCounts.codex)
                        unifiedHarnessPill(title: "自己", color: Color.white.opacity(0.75), filter: .manualSelf, harnessValue: nil, count: harnessCounts.manual)
                    }
                }
                .frame(maxWidth: .infinity)
            }

            // Input line
            HStack(spacing: 6) {
                TextField("记「\(shortComposerProjectLabel(effectiveDraftProject)) · \(draftHarnessDisplayLabel)」待办（然后/-> 串行，+/同时 并行）…", text: $newTodoText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(.white)
                    .focused($isComposerFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6.5)
                    .background(Color.white.opacity(isComposerFocused ? 0.105 : 0.075))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.white.opacity(isComposerFocused ? 0.22 : 0.07), lineWidth: 0.7)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onSubmit {
                        submitNewTodo()
                    }
                    .onChange(of: newTodoText) { _, newValue in
                        if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            disableAutoSplitForDraft = false
                            overrideDraftPlanKind = nil
                        }
                    }
                    .onChange(of: isComposerFocused) { _, focused in
                        if focused {
                            installTopComposerKeyMonitor()
                        } else {
                            removeTopComposerKeyMonitor()
                        }
                    }
                    .onDisappear {
                        removeTopComposerKeyMonitor()
                    }

                Button {
                    submitNewTodo()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.black)
                        .frame(width: 28, height: 28)
                        .background(
                            newTodoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.white.opacity(0.25)
                                : Color.white.opacity(0.92)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(newTodoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            // Live smart auto-split preview strip (only appears when serial/parallel connectors are detected)
            if let plan = effectiveMainParsedPlan, !disableAutoSplitForDraft {
                let effectiveKind = overrideDraftPlanKind ?? plan.primaryKind
                let tint: Color = effectiveKind == .serial ? TerminalColors.amber : TerminalColors.blue
                let previewNames = ([plan.mainTitle] + plan.steps.map(\.title))
                    .map { $0.count > 10 ? String($0.prefix(9)) + "…" : $0 }
                    .joined(separator: effectiveKind == .serial ? "  ›  " : "  ·  ")

                HStack(spacing: 6) {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)

                    Text("拆为 \(plan.totalCount) 步\(effectiveKind.label)：\(previewNames)")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            overrideDraftPlanKind = (effectiveKind == .serial) ? .parallel : .serial
                        }
                    } label: {
                        Text(effectiveKind == .serial ? "转并行" : "转串行")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(tint.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("按 Tab 也可快速切换串/并行")

                    Button("单条") {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            disableAutoSplitForDraft = true
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5))
                    .foregroundColor(.white.opacity(0.42))
                    .help("按 Shift+回车 也可保持单条")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(8)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 11))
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
            // Tab (48): when smart split preview is active, seamlessly flip Serial <-> Parallel!
            if event.keyCode == 48 {
                if let plan = TaskIntentParser.parseMainInput(newTodoText), !disableAutoSplitForDraft {
                    DispatchQueue.main.async {
                        let current = overrideDraftPlanKind ?? plan.primaryKind
                        withAnimation(.easeInOut(duration: 0.14)) {
                            overrideDraftPlanKind = (current == .serial) ? .parallel : .serial
                        }
                    }
                    return nil
                }
            }
            // Shift + Return (36): submit as a single unsplit task even if connectors are present
            if event.keyCode == 36 && event.modifierFlags.contains(.shift) {
                if !newTodoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DispatchQueue.main.async {
                        submitNewTodo(forceSingle: true)
                    }
                    return nil
                }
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
        let rawTrimmed = newTodoText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTrimmed.isEmpty else { return }

        var targetProject = effectiveDraftProject
        var bodyText = rawTrimmed
        if rawTrimmed.hasPrefix("@") {
            let parts = rawTrimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2 {
                targetProject = String(parts[0].dropFirst())
                bodyText = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let matchedProj = recentProjects.first {
            $0.name.caseInsensitiveCompare(targetProject) == .orderedSame
        }

        if !forceSingle, !disableAutoSplitForDraft, let plan = TaskIntentParser.parseMainInput(bodyText) {
            var currentLevel = 0
            let subtasks: [PersonalSubtask] = plan.steps.map { step in
                let relation = overrideDraftPlanKind ?? step.relation
                if relation == .serial {
                    currentLevel = min(currentLevel + 1, 4)
                }
                return PersonalSubtask(
                    title: step.title,
                    isCompleted: false,
                    harness: nil,
                    relation: relation,
                    indentLevel: currentLevel
                )
            }
            if let created = todoStore.add(
                rawTitle: plan.mainTitle,
                defaultProject: targetProject,
                projectPath: matchedProj?.path,
                sourceHarness: draftHarness,
                initialSubtasks: subtasks
            ) {
                projectsStore.recordUsage(projectName: created.projectName)
                newTodoText = ""
                disableAutoSplitForDraft = false
                overrideDraftPlanKind = nil
            }
            return
        }

        if let created = todoStore.add(
            rawTitle: bodyText,
            defaultProject: targetProject,
            projectPath: matchedProj?.path,
            sourceHarness: draftHarness
        ) {
            projectsStore.recordUsage(projectName: created.projectName)
            newTodoText = ""
            disableAutoSplitForDraft = false
            overrideDraftPlanKind = nil
        }
    }

    private func copyText(for item: PersonalTodoItem) -> String {
        guard !item.subtasks.isEmpty else { return item.title }
        var lines = [item.title]
        for sub in item.subtasks {
            let indent = String(repeating: "  ", count: max(0, sub.indentLevel))
            lines.append("\(indent)- \(sub.isCompleted ? "[x]" : "[ ]") \(sub.title)")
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
            Text("当前暂无待办 ✨")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.48))
            Text("选一个项目与 Claude / AGY / Codex，在上方输入回车即可记录")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.28))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Project Group Header (High-Priority Draggable to Reorder Project Cards)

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
                        .foregroundColor(.white.opacity(0.65))
                        .frame(width: 18, height: 18)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("在「\(title)」下添加任务")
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
            Button("在「\(title)」下添加任务") { onQuickAddHere() }
            Button(isCollapsed ? "展开分组" : "收起分组") { onToggleCollapse() }
        }
    }
}

// MARK: - 60fps Edge Auto-Scroller for macOS SwiftUI ScrollView During Drag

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

// MARK: - Shared Reference-Counted ⌘Z / ⇧⌘Z Coordinator (Prevents Double-Undo When Both Notch & Floating Window Are Open)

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
            // Physical keyCode 6 == 'Z' (works cleanly in both English and Chinese Pinyin IME!)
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
                    : (tv.undoManager?.canUndo == true || !tv.string.isEmpty)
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

// MARK: - Compact In-Panel Due Reminder Strip (Isolated Observer)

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

