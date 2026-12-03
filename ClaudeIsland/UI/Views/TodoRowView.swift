//
//  TodoRowView.swift
//  VibeNotchMulti
//
//  Ultra-minimalist Task Thread Row:
//  - Clean header: click once to expand, click again to collapse (zero layout jump, minimal buttons)
//  - Pure indentation hierarchy: Parallel (shallow indent) vs Serial Next Task (deeper indent), zero arrow clutter
//  - Drag & drop reordering for child steps; completing main task auto-promotes first uncompleted serial step
//

import AppKit
import SwiftUI

private enum HoldActionHint: Equatable {
    case complete
    case delete

    var text: String {
        switch self {
        case .complete: return "长按完成 · 双击编辑"
        case .delete: return "长按删除"
        }
    }

    var color: Color {
        switch self {
        case .complete: return TerminalColors.green
        case .delete: return .red
        }
    }
}

/// Pure, oscillation-proof drag reorder geometry engine.
/// Operates on frozen frames captured once at drag start:
/// - Dragged item tracks cursor 1:1 with `animation = nil` (zero stutter, zero jumps)
/// - Non-dragged siblings glide out of the way via pure GPU `.offset(y:)` springs
/// - Store mutations & disk writes happen ONCE on drop with exact residual spring settle
enum DragReorderMath {
    static func computeTargetIndex(
        originIdx: Int,
        currentTargetIdx: Int,
        dragOffsetY: CGFloat,
        frozenFrames: [CGRect],
        maxOverlap: CGFloat = 52
    ) -> Int {
        guard originIdx >= 0 && originIdx < frozenFrames.count else { return currentTargetIdx }
        let originFrame = frozenFrames[originIdx]
        let visualTop = originFrame.minY + dragOffsetY
        let visualBottom = originFrame.maxY + dragOffsetY
        let hysteresis: CGFloat = 20

        var idx = max(0, min(currentTargetIdx, frozenFrames.count - 1))

        // Move UP across boundaries
        while idx > 0 {
            let upper = frozenFrames[idx - 1]
            if idx <= originIdx {
                let triggerY = upper.maxY - min(upper.height * 0.45, maxOverlap)
                if visualTop < triggerY {
                    idx -= 1
                    continue
                }
            } else {
                let downLine = frozenFrames[idx].minY + min(frozenFrames[idx].height * 0.45, maxOverlap)
                if visualBottom < downLine - hysteresis {
                    idx -= 1
                    continue
                }
            }
            break
        }

        // Move DOWN across boundaries
        while idx + 1 < frozenFrames.count {
            let lower = frozenFrames[idx + 1]
            if idx >= originIdx {
                let triggerY = lower.minY + min(lower.height * 0.45, maxOverlap)
                if visualBottom > triggerY {
                    idx += 1
                    continue
                }
            } else {
                let upLine = frozenFrames[idx].maxY - min(frozenFrames[idx].height * 0.45, maxOverlap)
                if visualTop > upLine + hysteresis {
                    idx += 1
                    continue
                }
            }
            break
        }

        return idx
    }

    static func siblingDisplacement(
        itemIdx: Int,
        originIdx: Int,
        targetIdx: Int,
        draggedHeight: CGFloat,
        spacing: CGFloat
    ) -> CGFloat {
        guard itemIdx != originIdx else { return 0 }
        let shift = draggedHeight + spacing
        if targetIdx < originIdx && itemIdx >= targetIdx && itemIdx < originIdx {
            return shift
        }
        if targetIdx > originIdx && itemIdx > originIdx && itemIdx <= targetIdx {
            return -shift
        }
        return 0
    }

    static func residualSettleOffset(
        originIdx: Int,
        targetIdx: Int,
        dragOffsetY: CGFloat,
        frozenFrames: [CGRect]
    ) -> CGFloat {
        guard originIdx >= 0 && originIdx < frozenFrames.count,
              targetIdx >= 0 && targetIdx < frozenFrames.count else { return 0 }
        let originFrame = frozenFrames[originIdx]
        let releasedTop = originFrame.minY + dragOffsetY
        let finalTop: CGFloat
        if targetIdx < originIdx {
            finalTop = frozenFrames[targetIdx].minY
        } else if targetIdx > originIdx {
            finalTop = frozenFrames[targetIdx].maxY - originFrame.height
        } else {
            finalTop = originFrame.minY
        }
        return releasedTop - finalTop
    }
}

private enum StepInsertAnchor: Equatable {
    case afterMain
    case afterStep(String)
    case atEnd
    case notesOnly
}

struct TodoRow: View {
    let item: PersonalTodoItem
    @ObservedObject var todoStore: TodoStore
    let recentProjects: [RecentProject]
    let isCopied: Bool
    var showProjectBadge: Bool = false
    var isDraggingCard: Bool = false
    var dropBannerText: String? = nil
    var onCardDragChanged: ((CGFloat, CGFloat, CGFloat) -> Void)? = nil
    var onCardDragEnded: (() -> Void)? = nil
    var onStepExternalDragChanged: ((String, CGFloat?) -> Void)? = nil
    var onStepExternalDragEnded: ((String) -> Void)? = nil
    @Binding var isExpanded: Bool
    @Binding var isTreeCollapsed: Bool
    let onCopy: () -> Void

    @State private var isHovered = false
    @State private var showMainReminderPopover = false

    // In-place main title edit
    @State private var isEditingTitle = false
    @State private var titleCancelled = false
    @State private var draftTitle = ""
    @FocusState private var isTitleFocused: Bool

    // Live auto-saving thread notes
    @State private var draftNotes = ""
    @State private var notesLoadedForId = ""
    @FocusState private var isNotesFocused: Bool

    // Inline subtask composer — always anchors directly below the clicked task (never stuck at tail!)
    @State private var insertAnchor: StepInsertAnchor = .afterMain
    @State private var newStepText = ""
    @State private var newStepRelation: StepRelation = .serial
    @State private var newStepHarness: AgentHarness? = nil
    @State private var didManuallyOverrideRelation = false
    @State private var disableChildAutoSplit = false
    @FocusState private var isNewStepFocused: Bool
    @State private var composerKeyMonitor: Any? = nil

    // 120fps pure GPU-transform drag state for child steps (zero mid-drag mutations!)
    @State private var draggingStepId: String? = nil
    @State private var stepFrameCache = FrameCache()
    @State private var frozenStepSlotIds: [String] = []
    @State private var frozenStepSlotFrames: [CGRect] = []
    @State private var stepOriginSlot: Int = 0
    @State private var stepTargetSlot: Int = 0
    @State private var stepDragOffsetY: CGFloat = 0
    @State private var stepPreviewIndentDelta: Int = 0
    @State private var settlingStepId: String? = nil
    @State private var settlingStepOffsetY: CGFloat = 0
    @State private var isDraggingStepExternally: Bool = false
    @State private var didJustDragCard: Bool = false
    @State private var didJustDragStep: Bool = false
    @State private var collapsedStepIds: Set<String> = []
    @State private var lastSingleTapAt: Date = .distantPast
    @State private var lastSingleTapRevert: (() -> Void)? = nil

    // Tactile hold-to-complete sweep/sparkle/sheen/slash & hold-to-delete sweep/shake/slash animations for Main Task
    @State private var mainCompleteProgress: CGFloat = 0
    @State private var isMainCompleting: Bool = false
    @State private var mainCompleteBurst: CGFloat = 0
    @State private var mainCompleteStrike: CGFloat = 0
    @State private var mainCompleteSheen: CGFloat = 0
    @State private var mainCompleteBadge: CGFloat = 0
    @State private var mainCelebrationPop: Bool = false
    @State private var mainRewardEvent: TaskRewardEvent? = nil
    @State private var mainCompleteToken: Int = 0
    @State private var mainPendingCompletionId: UUID? = nil

    @State private var mainDeleteProgress: CGFloat = 0
    @State private var isMainDeletingSlash: Bool = false
    @State private var mainDeleteStrike: CGFloat = 0
    @State private var mainDeleteShakeX: CGFloat = 0
    @State private var isMainDeleteDismissing: Bool = false
    @State private var mainHoldHint: HoldActionHint? = nil
    @State private var mainHintToken: Int = 0

    private var harnessLabel: String {
        switch item.sourceHarness {
        case .claudeCode: return "Claude"
        case .antigravity: return "AGY"
        case .codex: return "Codex"
        case nil: return "自己"
        }
    }

    private var harnessColor: Color {
        item.sourceHarness?.accentColor ?? Color.white.opacity(0.6)
    }

    private var firstUncompletedSerialId: String? {
        item.subtasks.first(where: { $0.indentLevel >= 1 && !$0.isCompleted })?.id
    }

    private var splittableMainPlan: ParsedTaskPlan? {
        TaskIntentParser.parseMainInput(item.title)
    }

    private var liveChildPlan: ParsedChildPlan {
        guard !newStepText.isEmpty else {
            return ParsedChildPlan(steps: [], detectedRelation: nil)
        }
        return TaskIntentParser.parseChildInput(newStepText, fallbackRelation: newStepRelation)
    }

    /// Leading indentation for a stored step based on its explicit indentLevel:
    /// - level 0: flush with main task (9.5pt, center-aligned with main task circle)
    /// - level 1..4: clean 16pt staircase steps (26pt -> 42pt -> 58pt -> 74pt)
    private func leadingIndent(for step: PersonalSubtask) -> CGFloat {
        step.indentLevel == 0 ? 9.5 : (10 + CGFloat(min(step.indentLevel, 4)) * 16)
    }

    private var activeAnchorLevel: Int {
        switch insertAnchor {
        case .afterMain, .notesOnly:
            return 0
        case .afterStep(let stepId):
            return item.subtasks.first(where: { $0.id == stepId })?.indentLevel ?? 0
        case .atEnd:
            return item.subtasks.last?.indentLevel ?? 0
        }
    }

    /// Preview indent for the inline composer so toggling Serial/Parallel slides smoothly to the exact target column
    private var composerLeadingIndent: CGFloat {
        let targetLevel = (newStepRelation == .serial)
            ? min(activeAnchorLevel + 1, 4)
            : activeAnchorLevel
        return targetLevel == 0 ? 9 : (9 + CGFloat(targetLevel) * 16)
    }

    private func contextualDefaultRelation(for anchor: StepInsertAnchor) -> StepRelation {
        switch anchor {
        case .afterMain, .afterStep, .notesOnly:
            // Clicking '+' on ANY task always defaults to creating an indented serial child belonging to THAT task!
            return .serial
        case .atEnd:
            guard let last = item.subtasks.last else { return .serial }
            return last.relation
        }
    }

    private var rowFillColor: Color {
        if dropBannerText != nil { return TerminalColors.amber.opacity(0.08) }
        if isDraggingCard { return Color.white.opacity(0.11) }
        if isExpanded { return Color.white.opacity(0.07) }
        if !item.subtasks.isEmpty { return Color.white.opacity(0.03) }
        return isHovered ? Color.white.opacity(0.05) : Color.clear
    }

    private var rowBorderColor: Color {
        if dropBannerText != nil { return TerminalColors.amber.opacity(0.75) }
        if isDraggingCard { return Color.white.opacity(0.28) }
        if isExpanded { return Color.white.opacity(0.16) }
        if !item.subtasks.isEmpty { return Color.white.opacity(0.07) }
        return Color.clear
    }

    private func visualOffsetForStep(_ id: String) -> CGFloat {
        if draggingStepId == id {
            return stepDragOffsetY
        }
        if settlingStepId == id {
            return settlingStepOffsetY
        }
        guard draggingStepId != nil,
              !isDraggingStepExternally,
              let slotIdx = frozenStepSlotIds.firstIndex(of: id),
              stepOriginSlot < frozenStepSlotFrames.count else { return 0 }
        return DragReorderMath.siblingDisplacement(
            itemIdx: slotIdx,
            originIdx: stepOriginSlot,
            targetIdx: stepTargetSlot,
            draggedHeight: frozenStepSlotFrames[stepOriginSlot].height,
            spacing: 2
        )
    }

    private func childSubtreeCount(at idx: Int, in steps: [PersonalSubtask]) -> Int {
        guard idx < steps.count else { return 0 }
        let baseLevel = steps[idx].indentLevel
        var count = 0
        var scan = idx + 1
        while scan < steps.count && steps[scan].indentLevel > baseLevel {
            count += 1
            scan += 1
        }
        return count
    }

    private func visibleStepIndices(in steps: [PersonalSubtask]) -> [Int] {
        var visible: [Int] = []
        var hiddenAboveLevel: Int? = nil
        for (idx, step) in steps.enumerated() {
            if let threshold = hiddenAboveLevel {
                if step.indentLevel > threshold {
                    continue
                } else {
                    hiddenAboveLevel = nil
                }
            }
            visible.append(idx)
            if collapsedStepIds.contains(step.id) {
                hiddenAboveLevel = step.indentLevel
            }
        }
        return visible
    }

    private func handleStepDragChanged(originStepId: String, location: CGPoint, startLocation: CGPoint) {
        if draggingStepId == nil {
            let visible = visibleStepIndices(in: item.subtasks).map { item.subtasks[$0].id }
            let slotIds = ["__main__"] + visible
            guard let originIdx = slotIds.firstIndex(of: originStepId) else { return }
            let frames = slotIds.map { stepFrameCache.frames[$0] ?? .zero }
            frozenStepSlotIds = slotIds
            frozenStepSlotFrames = frames
            stepOriginSlot = originIdx
            stepTargetSlot = originIdx
            stepDragOffsetY = 0
            stepPreviewIndentDelta = 0
            settlingStepId = nil
            settlingStepOffsetY = 0
            draggingStepId = originStepId
            didJustDragStep = true
            isDraggingStepExternally = false
        }

        let dy = location.y - startLocation.y
        stepDragOffsetY = dy

        // Check if dragged OUTSIDE this card vertically -> transfer ownership to another card/project!
        if let cardFrame = stepFrameCache.frames["__card__"],
           onStepExternalDragChanged != nil,
           (location.y < cardFrame.minY - 8 || location.y > cardFrame.maxY + 8) {
            isDraggingStepExternally = true
            stepPreviewIndentDelta = 0
            onStepExternalDragChanged?(originStepId, location.y)
            return
        } else if isDraggingStepExternally {
            isDraggingStepExternally = false
            onStepExternalDragChanged?(originStepId, nil)
        }

        // Pure GPU-transform target slot computation (zero store mutation mid-drag!)
        let nextSlot = DragReorderMath.computeTargetIndex(
            originIdx: stepOriginSlot,
            currentTargetIdx: stepTargetSlot,
            dragOffsetY: dy,
            frozenFrames: frozenStepSlotFrames,
            maxOverlap: 22
        )
        if nextSlot != stepTargetSlot {
            stepTargetSlot = nextSlot
        }

        // Live horizontal Python-indent preview (applied on drop, zero mutation mid-drag!)
        if stepTargetSlot >= 1,
           let step = item.subtasks.first(where: { $0.id == originStepId }) {
            let rawSteps = Int(((location.x - startLocation.x) / 22.0).rounded(.towardZero))
            let prevLevel: Int = {
                if stepTargetSlot == 1 { return 0 }
                let prevId = frozenStepSlotIds[stepTargetSlot - 1]
                if prevId == originStepId {
                    let prev2 = stepTargetSlot >= 2 ? frozenStepSlotIds[stepTargetSlot - 2] : "__main__"
                    return item.subtasks.first(where: { $0.id == prev2 })?.indentLevel ?? 0
                }
                return item.subtasks.first(where: { $0.id == prevId })?.indentLevel ?? 0
            }()
            let minDelta = -step.indentLevel
            let maxDelta = min(prevLevel + 1, 4) - step.indentLevel
            let clamped = max(minDelta, min(rawSteps, maxDelta))
            if clamped != stepPreviewIndentDelta {
                withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.85)) {
                    stepPreviewIndentDelta = clamped
                }
            }
        } else if stepPreviewIndentDelta != 0 {
            withAnimation(.interactiveSpring(response: 0.18, dampingFraction: 0.85)) {
                stepPreviewIndentDelta = 0
            }
        }
    }

    private func handleStepDragEnded() {
        guard let activeId = draggingStepId else { return }
        let wasExternal = isDraggingStepExternally
        let originSlot = stepOriginSlot
        let targetSlot = stepTargetSlot
        let dy = stepDragOffsetY
        let indentDelta = stepPreviewIndentDelta
        let frames = frozenStepSlotFrames
        let slotIds = frozenStepSlotIds

        isDraggingStepExternally = false

        if wasExternal {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                draggingStepId = nil
                stepDragOffsetY = 0
                stepPreviewIndentDelta = 0
            }
            onStepExternalDragEnded?(activeId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                didJustDragStep = false
            }
            return
        }

        let residual = DragReorderMath.residualSettleOffset(
            originIdx: originSlot,
            targetIdx: targetSlot,
            dragOffsetY: dy,
            frozenFrames: frames
        )

        var settleTargetId = activeId
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if targetSlot == 0 && originSlot > 0 {
                _ = todoStore.swapSubtaskWithMain(in: item, subtaskId: activeId)
                settleTargetId = "__main__"
            } else if targetSlot != originSlot && targetSlot >= 1 && targetSlot < slotIds.count {
                let targetStepId = slotIds[targetSlot]
                todoStore.reorderSubtask(in: item, fromId: activeId, toId: targetStepId)
            }
            if indentDelta != 0 && targetSlot >= 1 {
                todoStore.adjustSubtaskIndent(in: item, subtaskId: activeId, delta: indentDelta)
            }
            draggingStepId = nil
            stepDragOffsetY = 0
            stepPreviewIndentDelta = 0
            settlingStepId = settleTargetId
            settlingStepOffsetY = residual
        }

        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                settlingStepOffsetY = 0
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            if settlingStepId == settleTargetId {
                settlingStepId = nil
            }
            didJustDragStep = false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            anchoredHeaderRow

            if isExpanded, let plan = splittableMainPlan {
                splittablePlanBanner(plan)
                    .padding(.trailing, 9)
                    .transition(.opacity)
            }

            if isExpanded && insertAnchor == .afterMain {
                inlineStepComposer
                    .padding(.trailing, 9)
                    .padding(.bottom, item.subtasks.isEmpty || isTreeCollapsed ? 5 : 2.5)
                    .transition(.opacity)
            }

            if !item.subtasks.isEmpty {
                SmoothAccordion(isExpanded: !isTreeCollapsed, unclipWhenSettled: true) {
                    linkedStepsList
                }
            }

            if isExpanded && insertAnchor == .notesOnly {
                threadNotesField
                    .padding(.trailing, 9)
                    .padding(.bottom, 5)
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("todoListSpace"))
        } action: { frame in
            if draggingStepId == nil {
                stepFrameCache.frames["__card__"] = frame
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(rowFillColor)
                .shadow(
                    color: isDraggingCard ? .black.opacity(0.45) : .clear,
                    radius: isDraggingCard ? 10 : 0,
                    y: isDraggingCard ? 4 : 0
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(rowBorderColor, lineWidth: (isDraggingCard || dropBannerText != nil) ? 1.1 : 0.8)
        )
        .overlay(alignment: .topTrailing) {
            if let banner = dropBannerText {
                Text(banner)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(TerminalColors.amber)
                    .clipShape(Capsule())
                    .padding(.top, 5)
                    .padding(.trailing, 8)
                    .transition(.opacity)
            }
        }
        .opacity(isMainDeleteDismissing ? 0 : 1)
        .scaleEffect(isMainDeleteDismissing ? 0.97 : 1.0)
        .zIndex(isDraggingStepExternally ? 105 : 0)
        .onHover { hovering in
            if hovering {
                guard !ScrollActivityTracker.shared.isScrolling else { return }
                if !isHovered { isHovered = true }
            } else if isHovered {
                isHovered = false
            }
        }
        .onAppear {
            syncNotesFromItem()
        }
        .onChange(of: item.notes) { _, newNotes in
            if !isNotesFocused && draftNotes != newNotes {
                draftNotes = newNotes
            }
        }
        .onChange(of: item.title) { _, newTitle in
            if isEditingTitle {
                draftTitle = newTitle
            }
        }
        .onChange(of: isExpanded) { oldVal, newVal in
            if !oldVal && newVal {
                syncNotesFromItem()
                if !didManuallyOverrideRelation {
                    newStepRelation = contextualDefaultRelation(for: insertAnchor)
                }
                disableChildAutoSplit = false
                if !isEditingTitle && insertAnchor != .notesOnly {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        if isExpanded && !isEditingTitle {
                            isNewStepFocused = true
                        }
                    }
                }
            } else if oldVal && !newVal {
                removeComposerKeyMonitor()
                flushAllDrafts()
                insertAnchor = .afterMain
                didManuallyOverrideRelation = false
            }
        }
        .onChange(of: isNewStepFocused) { _, focused in
            if focused {
                installComposerKeyMonitor()
            } else {
                removeComposerKeyMonitor()
            }
        }
        .onChange(of: newStepText) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                didManuallyOverrideRelation = false
                disableChildAutoSplit = false
                return
            }
            if !didManuallyOverrideRelation,
               let detected = TaskIntentParser.parseChildInput(trimmed, fallbackRelation: newStepRelation).detectedRelation,
               detected != newStepRelation {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    newStepRelation = detected
                }
            }
        }
        .onDisappear {
            if let pendingId = mainPendingCompletionId {
                todoStore.unregisterPendingCompletion(pendingId)
                mainPendingCompletionId = nil
            }
            removeComposerKeyMonitor()
            flushAllDrafts()
        }
        .onExitCommand {
            if isEditingTitle {
                titleCancelled = true
                isEditingTitle = false
            } else if isExpanded {
                isExpanded = false
            }
        }
    }

    // MARK: - Keyboard Shortcuts (Tab / Shift+Tab / Shift+Enter, IME-safe)

    private func installComposerKeyMonitor() {
        removeComposerKeyMonitor()
        composerKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Never interfere while IME (e.g., Pinyin candidate selection) has marked text
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.hasMarkedText() {
                return event
            }
            // Tab (48): silky toggle between Serial (deeper indent) and Parallel (shallow indent)
            if event.keyCode == 48 {
                let isShift = event.modifierFlags.contains(.shift)
                DispatchQueue.main.async {
                    didManuallyOverrideRelation = true
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                        if isShift {
                            newStepRelation = .parallel
                        } else {
                            newStepRelation = (newStepRelation == .serial) ? .parallel : .serial
                        }
                    }
                }
                return nil
            }
            // Shift + Return (36): submit immediately with opposite relation
            if event.keyCode == 36 && event.modifierFlags.contains(.shift) {
                DispatchQueue.main.async {
                    let opposite: StepRelation = (newStepRelation == .serial) ? .parallel : .serial
                    submitNewStep(forcedRelation: opposite)
                }
                return nil
            }
            return event
        }
    }

    private func removeComposerKeyMonitor() {
        if let monitor = composerKeyMonitor {
            NSEvent.removeMonitor(monitor)
            composerKeyMonitor = nil
        }
    }

    // MARK: - State & Auto-Save

    private func syncNotesFromItem() {
        draftNotes = item.notes
        notesLoadedForId = item.id
    }

    private func flushAllDrafts() {
        if isEditingTitle && !titleCancelled {
            todoStore.updateTitle(item, title: draftTitle)
            isEditingTitle = false
        }
        if notesLoadedForId == item.id && draftNotes.trimmingCharacters(in: .whitespacesAndNewlines) != item.notes {
            todoStore.updateNotes(item, notes: draftNotes)
        }
        let trimmedStep = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedStep.isEmpty {
            commitStepDraft(trimmedStep, forcedRelation: nil)
            newStepText = ""
            didManuallyOverrideRelation = false
            disableChildAutoSplit = false
        }
    }

    private func startInlineTitleEdit() {
        titleCancelled = false
        draftTitle = item.title
        isEditingTitle = true
        TaskHaptics.toggleFold()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            NSApp.activate(ignoringOtherApps: true)
            isTitleFocused = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            if isEditingTitle && !isTitleFocused {
                isTitleFocused = true
            }
        }
    }

    private func openInsertComposer(at anchor: StepInsertAnchor, preferredRelation: StepRelation? = nil) {
        let trimmed = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && insertAnchor != anchor {
            commitStepDraft(trimmed, forcedRelation: nil)
            newStepText = ""
        }
        isTreeCollapsed = false
        if case .afterStep(let stepId) = anchor {
            collapsedStepIds.remove(stepId)
        }
        insertAnchor = anchor
        newStepRelation = preferredRelation ?? contextualDefaultRelation(for: anchor)
        didManuallyOverrideRelation = (preferredRelation != nil)
        disableChildAutoSplit = false
        isExpanded = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if isExpanded && !isEditingTitle {
                isNewStepFocused = true
            }
        }
    }

    private func commitStepDraft(_ raw: String, forcedRelation: StepRelation?) {
        let afterStepId: String?
        let insertAtTop: Bool
        switch insertAnchor {
        case .afterMain, .notesOnly:
            afterStepId = nil
            insertAtTop = true
        case .afterStep(let id):
            afterStepId = id
            insertAtTop = false
        case .atEnd:
            afterStepId = nil
            insertAtTop = false
        }

        let parsed = TaskIntentParser.parseChildInput(raw, fallbackRelation: forcedRelation ?? newStepRelation)
        let createdLastId: String?
        if parsed.isMultiStep && !disableChildAutoSplit {
            let drafts: [ParsedSubstepDraft]
            if let forced = forcedRelation {
                drafts = parsed.steps.map { ParsedSubstepDraft(title: $0.title, relation: forced) }
            } else if didManuallyOverrideRelation {
                drafts = parsed.steps.map { ParsedSubstepDraft(title: $0.title, relation: newStepRelation) }
            } else {
                drafts = parsed.steps
            }
            createdLastId = todoStore.addSubtasks(
                to: item,
                drafts: drafts,
                harness: newStepHarness,
                afterStepId: afterStepId,
                insertAtTop: insertAtTop
            )
        } else if let first = parsed.steps.first {
            let relation = forcedRelation ?? (didManuallyOverrideRelation ? newStepRelation : first.relation)
            createdLastId = todoStore.addSubtask(
                to: item,
                title: first.title,
                harness: newStepHarness,
                relation: relation,
                afterStepId: afterStepId,
                insertAtTop: insertAtTop
            )
        } else {
            createdLastId = nil
        }

        // Keep consecutive Enter insertions flowing directly beneath the newly inserted child at the same level!
        if let newId = createdLastId {
            insertAnchor = .afterStep(newId)
            newStepRelation = .parallel
            didManuallyOverrideRelation = true
        }
    }

    private func submitNewStep(forcedRelation: StepRelation? = nil) {
        let trimmed = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
            commitStepDraft(trimmed, forcedRelation: forcedRelation)
        }
        newStepText = ""
        disableChildAutoSplit = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            isNewStepFocused = true
        }
    }

    // MARK: - 1. Minimalist Anchored Header Row

    private var mainRowScale: CGFloat {
        if isMainDeleteDismissing { return 0.95 }
        if mainCelebrationPop { return 1.018 }
        if mainCompleteProgress > 0.01 && !isMainCompleting { return 0.992 }
        if mainDeleteProgress > 0.01 && !isMainDeletingSlash { return 0.992 }
        return 1.0
    }

    private func cancelMainCompletionAnimation(cancelCelebration: Bool) {
        mainCompleteToken += 1
        if let pendingId = mainPendingCompletionId {
            todoStore.unregisterPendingCompletion(pendingId)
            mainPendingCompletionId = nil
        }
        withAnimation(.easeOut(duration: 0.16)) {
            isMainCompleting = false
            mainCompleteProgress = 0
            mainCompleteBurst = 0
            mainCompleteStrike = 0
            mainCompleteSheen = 0
            mainCompleteBadge = 0
            mainCelebrationPop = false
            mainRewardEvent = nil
        }
        if cancelCelebration {
            TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: true)
            TaskHaptics.uncheck()
        }
    }

    private func triggerMainComplete(fromHold: Bool = false) {
        flushAllDrafts()
        if item.isCompleted {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                todoStore.toggleCompleted(item)
            }
            return
        }
        guard !isMainCompleting && !isMainDeletingSlash else { return }

        mainCompleteToken += 1
        let token = mainCompleteToken

        mainHoldHint = nil
        isMainCompleting = true
        mainCompleteProgress = 1.0
        mainCompleteBurst = 0
        mainCompleteStrike = 0
        mainCompleteSheen = 0
        mainCompleteBadge = 0

        let hasUncompletedSubtask = item.subtasks.contains(where: { !$0.isCompleted })
        let isThreadFinalClear = !hasUncompletedSubtask && !item.subtasks.isEmpty
        let remainingInProject = todoStore.pendingItems.filter {
            $0.projectName.caseInsensitiveCompare(item.projectName) == .orderedSame
        }.count
        let isProjectCleared = !hasUncompletedSubtask && remainingInProject == 1

        let reward = TaskRewardEngine.shared.recordCompletion(
            isPromotingNext: hasUncompletedSubtask,
            isThreadFinalClear: isThreadFinalClear,
            isPinned: item.isPinned,
            isProjectCleared: isProjectCleared
        )
        mainRewardEvent = reward
        TaskHaptics.playReward(reward, fromHold: fromHold)

        // Allow ⌘Z to immediately abort this in-flight completion & stop the trackpad vibration!
        let pendingId = todoStore.registerPendingCompletion(label: "完成任务") {
            cancelMainCompletionAnimation(cancelCelebration: false)
        }
        mainPendingCompletionId = pendingId

        withAnimation(.spring(response: 0.22, dampingFraction: 0.56)) {
            mainCelebrationPop = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            guard mainCompleteToken == token else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                mainCelebrationPop = false
            }
        }
        withAnimation(.easeOut(duration: 0.80)) {
            mainCompleteBurst = 1.0
        }
        withAnimation(.easeOut(duration: 0.82)) {
            mainCompleteBadge = 1.0
        }
        withAnimation(.easeInOut(duration: 0.78)) {
            mainCompleteSheen = 1.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            guard mainCompleteToken == token else { return }
            withAnimation(.easeInOut(duration: 0.45)) {
                mainCompleteStrike = 1.0
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            guard mainCompleteToken == token else { return }
            todoStore.unregisterPendingCompletion(pendingId)
            if mainPendingCompletionId == pendingId {
                mainPendingCompletionId = nil
            }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                todoStore.toggleCompleted(item)
            }
            isMainCompleting = false
            mainCompleteProgress = 0
            mainCompleteBurst = 0
            mainCompleteStrike = 0
            mainCompleteSheen = 0
            mainCompleteBadge = 0
            mainCelebrationPop = false
            mainRewardEvent = nil
        }
    }

    private func triggerMainDeleteSlash() {
        guard !isMainDeletingSlash else { return }
        mainHoldHint = nil
        isMainDeletingSlash = true
        mainDeleteProgress = 1.0
        mainDeleteStrike = 0

        // Soft composed micro-recoil
        withAnimation(.easeOut(duration: 0.06)) { mainDeleteShakeX = 2.0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            withAnimation(.easeInOut(duration: 0.06)) { mainDeleteShakeX = -1.2 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeOut(duration: 0.08)) { mainDeleteShakeX = 0 }
        }

        withAnimation(.easeInOut(duration: 0.42)) {
            mainDeleteStrike = 1.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.44) {
            withAnimation(.easeInOut(duration: 0.26)) {
                isMainDeleteDismissing = true
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                todoStore.delete(item)
            }
        }
    }

    private func flashMainHoldHint(_ hint: HoldActionHint) {
        mainHintToken += 1
        let token = mainHintToken
        withAnimation(.easeInOut(duration: 0.14)) {
            mainHoldHint = hint
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) {
            guard mainHintToken == token else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                mainHoldHint = nil
            }
        }
    }

    private var anchoredHeaderRow: some View {
        HStack(alignment: .center, spacing: 7) {
            // Hold-or-click checkbox: smooth left-to-right green sweep + dual shockwave & confetti + spark slash
            HoldToCompleteCheckbox(
                isCompleted: item.isCompleted,
                isAnimatingComplete: isMainCompleting,
                burstProgress: mainCompleteBurst,
                celebrationColor: mainRewardEvent?.rarity.accentColor ?? TerminalColors.green,
                idleColor: item.isPinned ? TerminalColors.amber : .white.opacity(0.46),
                iconSize: 13.5,
                frameSize: 18,
                isPromotingNext: item.subtasks.contains(where: { !$0.isCompleted }),
                progress: $mainCompleteProgress,
                onShortTapWhenCompleted: { triggerMainComplete(fromHold: false) },
                onShortTapWhenActive: { flashMainHoldHint(.complete) },
                onCancelCompleting: { cancelMainCompletionAnimation(cancelCelebration: true) },
                onHoldComplete: { triggerMainComplete(fromHold: false) }
            )
            .help(item.isCompleted ? "点击取消完成" : (item.hasNextSerialStep ? "点击圆圈直接完成并由下一项顶上（长按标题可走进度条）" : "点击圆圈直接完成（长按标题可走进度条）"))

            // Project Tag (shown only when ungrouped, e.g. completed archive; grouped sections show project in section header)
            if showProjectBadge {
                Menu {
                    Button(RecentProjectsStore.globalPlanName) {
                        todoStore.updateProject(item, projectName: RecentProjectsStore.globalPlanName, projectPath: nil)
                    }
                    if !recentProjects.isEmpty {
                        Divider()
                        ForEach(recentProjects) { proj in
                            Button(proj.name) {
                                todoStore.updateProject(item, projectName: proj.name, projectPath: proj.path)
                                RecentProjectsStore.shared.recordUsage(projectName: proj.name)
                            }
                        }
                    }
                } label: {
                    Text(item.projectName.count > 14 ? String(item.projectName.prefix(13)) + "…" : item.projectName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.72))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(0.09))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            // Harness Badge (clickable)
            Menu {
                Button("Claude") { todoStore.updateHarness(item, harness: .claudeCode) }
                Button("AGY") { todoStore.updateHarness(item, harness: .antigravity) }
                Button("Codex") { todoStore.updateHarness(item, harness: .codex) }
                Divider()
                Button("自己完成") { todoStore.updateHarness(item, harness: nil) }
            } label: {
                Text(harnessLabel)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(harnessColor)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(harnessColor.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            // Title: press & hold directly on row to walk progress & complete; ONLY double-click opens edit!
            if isEditingTitle {
                TextField("修改任务…", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white)
                    .focused($isTitleFocused)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .onSubmit {
                        todoStore.updateTitle(item, title: draftTitle)
                        isEditingTitle = false
                    }
                    .onChange(of: isTitleFocused) { oldFocused, newFocused in
                        if oldFocused && !newFocused && isEditingTitle && !titleCancelled {
                            todoStore.updateTitle(item, title: draftTitle)
                            isEditingTitle = false
                        }
                    }
            } else {
                Text(item.title)
                    .font(.system(size: 12.5, weight: item.isPinned ? .semibold : .regular))
                    .foregroundColor(
                        isMainDeletingSlash
                            ? Color.red.opacity(0.62)
                            : ((item.isCompleted || isMainCompleting) ? .white.opacity(0.36) : .white.opacity(0.94))
                    )
                    .strikethrough(item.isCompleted)
                    .lineLimit(2)
                    .overlay {
                        if isMainCompleting {
                            AnimatedStrikethroughOverlay(
                                progress: mainCompleteStrike,
                                color: (mainRewardEvent?.rarity.accentColor ?? TerminalColors.green).opacity(0.95),
                                lineWidth: 1.6,
                                glowRadius: 3.0
                            )
                        } else if isMainDeletingSlash {
                            AnimatedStrikethroughOverlay(
                                progress: mainDeleteStrike,
                                color: Color.red.opacity(0.95),
                                lineWidth: 1.7,
                                glowRadius: 3.5
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                    .overlay {
                        RowTitleInteractionOverlay(
                            isHoldEnabled: !item.isCompleted && !isMainCompleting && !isMainDeletingSlash && !isDraggingCard && draggingStepId == nil,
                            holdDuration: 2.0,
                            isPromotingNext: item.subtasks.contains(where: { !$0.isCompleted }),
                            onProgress: { p in
                                if p == 0 {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        mainCompleteProgress = 0
                                    }
                                } else {
                                    mainCompleteProgress = p
                                }
                            },
                            onHoldComplete: { triggerMainComplete(fromHold: true) },
                            onDoubleClick: {
                                guard !isDraggingCard && !isMainCompleting && !isMainDeletingSlash else { return }
                                if Date().timeIntervalSince(lastSingleTapAt) < 0.50 {
                                    lastSingleTapRevert?()
                                    lastSingleTapRevert = nil
                                    lastSingleTapAt = .distantPast
                                }
                                startInlineTitleEdit()
                            },
                            onSingleTap: {
                                guard !isDraggingCard && !didJustDragCard && draggingStepId == nil && !isMainCompleting && !isMainDeletingSlash else { return }
                                if !item.subtasks.isEmpty {
                                    TaskHaptics.toggleFold()
                                    let prevCollapsed = isTreeCollapsed
                                    let prevExpanded = isExpanded
                                    lastSingleTapAt = Date()
                                    lastSingleTapRevert = {
                                        var t = Transaction()
                                        t.disablesAnimations = true
                                        withTransaction(t) {
                                            isTreeCollapsed = prevCollapsed
                                            isExpanded = prevExpanded
                                            if !prevExpanded {
                                                isNewStepFocused = false
                                            }
                                        }
                                    }
                                    if isExpanded {
                                        isExpanded = false
                                    } else {
                                        isTreeCollapsed.toggle()
                                    }
                                } else if isExpanded {
                                    // Leaf task with open composer: single click closes it cleanly;
                                    // never auto-pop composer on leaf click so double-click to edit stays 100% effortless!
                                    TaskHaptics.toggleFold()
                                    isExpanded = false
                                }
                            }
                        )
                    }
            }

            // Right controls: hover-only ✎/🗑 appear to the LEFT so anchored ⌄ and '+' NEVER shift under the cursor!
            HStack(spacing: 3) {
                if !item.notes.isEmpty && !isExpanded && mainHoldHint == nil && !isMainCompleting {
                    Button {
                        insertAnchor = .notesOnly
                        isExpanded.toggle()
                    } label: {
                        Circle()
                            .fill(TerminalColors.amber.opacity(0.85))
                            .frame(width: 6, height: 6)
                            .padding(3)
                    }
                    .buttonStyle(.plain)
                    .help("查看/编辑线程备注：\(item.notes)")
                }

                if let reminderAt = item.reminderAt, !item.isCompleted, !isMainCompleting, !isEditingTitle {
                    ReminderBadgePill(
                        reminderAt: reminderAt,
                        isFired: item.reminderFired,
                        compact: false
                    ) {
                        showMainReminderPopover = true
                    }
                    .popover(isPresented: $showMainReminderPopover, arrowEdge: .bottom) {
                        ReminderPickerPopover(
                            currentReminder: item.reminderAt,
                            onSave: { todoStore.setReminder(for: item, at: $0) },
                            onDismiss: { showMainReminderPopover = false }
                        )
                    }
                } else if (isHovered || showMainReminderPopover) && !item.isCompleted && !isEditingTitle && !isMainCompleting && !isMainDeletingSlash && mainDeleteProgress == 0 {
                    Button {
                        showMainReminderPopover = true
                    } label: {
                        Image(systemName: "bell")
                            .font(.system(size: 10))
                            .foregroundColor(showMainReminderPopover ? TerminalColors.amber : .white.opacity(0.46))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("设置定时提醒")
                    .popover(isPresented: $showMainReminderPopover, arrowEdge: .bottom) {
                        ReminderPickerPopover(
                            currentReminder: item.reminderAt,
                            onSave: { todoStore.setReminder(for: item, at: $0) },
                            onDismiss: { showMainReminderPopover = false }
                        )
                    }
                }

                if isMainCompleting {
                    CompletionFloatingBadge(
                        text: mainRewardEvent?.rowBadgeText ?? (item.subtasks.contains(where: { !$0.isCompleted }) ? "✓ 下一项顶上" : "✓ 完成"),
                        accentColor: mainRewardEvent?.rarity.accentColor ?? TerminalColors.green,
                        progress: mainCompleteBadge
                    )
                } else if let hint = mainHoldHint, !isEditingTitle {
                    Text(hint.text)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(hint.color.opacity(0.92))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(hint.color.opacity(0.15))
                        .clipShape(Capsule())
                        .transition(.opacity)
                }

                if (isHovered || mainDeleteProgress > 0 || isMainDeletingSlash || mainHoldHint == .delete) && !isEditingTitle {
                    Button(action: startInlineTitleEdit) {
                        Image(systemName: "pencil")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.5))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .opacity((mainDeleteProgress > 0 || isMainDeletingSlash) ? 0.2 : 1.0)
                    .allowsHitTesting(mainDeleteProgress == 0 && !isMainDeletingSlash)
                    .help("修改主任务")

                    HoldToDeleteButton(
                        iconName: "trash",
                        iconSize: 10,
                        frameSize: 18,
                        progress: $mainDeleteProgress,
                        onShortTap: { flashMainHoldHint(.delete) },
                        onHoldComplete: triggerMainDeleteSlash
                    )
                }

                if !item.subtasks.isEmpty && !isEditingTitle {
                    Button {
                        TaskHaptics.toggleFold()
                        if !isTreeCollapsed && isExpanded {
                            isExpanded = false
                        }
                        isTreeCollapsed.toggle()
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .rotationEffect(.degrees(isTreeCollapsed ? -90 : 0))
                                .animation(.spring(response: 0.26, dampingFraction: 0.88), value: isTreeCollapsed)
                            if isTreeCollapsed {
                                Text("\(item.subtasks.count)")
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                            }
                        }
                        .foregroundColor(.white.opacity(isTreeCollapsed ? 0.65 : (isHovered ? 0.6 : 0.28)))
                        .padding(.horizontal, isTreeCollapsed ? 5 : 4)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(isTreeCollapsed ? 0.1 : (isHovered ? 0.05 : 0)))
                        .clipShape(Capsule())
                        .animation(.spring(response: 0.24, dampingFraction: 0.90), value: isTreeCollapsed)
                    }
                    .buttonStyle(.plain)
                    .help(isTreeCollapsed ? "展开 \(item.subtasks.count) 条下属任务" : "收起下属任务")
                }

                if !isEditingTitle {
                    Button {
                        TaskHaptics.toggleFold()
                        if isExpanded && insertAnchor == .afterMain && newStepText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            isExpanded = false
                        } else {
                            openInsertComposer(at: .afterMain, preferredRelation: .serial)
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(isHovered ? 0.82 : 0.3))
                            .frame(width: 18, height: 18)
                            .background(Color.white.opacity(isHovered ? 0.08 : 0))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("为此任务添加子任务（默认串行，Tab 切并行）")
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, isEditingTitle ? 7 : 0)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("todoListSpace"))
        } action: { frame in
            if draggingStepId == nil {
                stepFrameCache.frames["__main__"] = frame
            }
        }
        .background(
            RowProgressWashBackground(
                completeProgress: mainCompleteProgress,
                isCompleteSlashing: isMainCompleting,
                completeSheenProgress: mainCompleteSheen,
                deleteProgress: mainDeleteProgress,
                isDeleteSlashing: isMainDeletingSlash,
                cornerRadius: 8
            )
        )
        .opacity(isMainDeleteDismissing ? 0 : 1)
        .offset(x: isMainDeleteDismissing ? 16 : mainDeleteShakeX, y: visualOffsetForStep("__main__"))
        .scaleEffect(mainRowScale)
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: mainRowScale)
        .animation(
            draggingStepId != nil ? .interactiveSpring(response: 0.22, dampingFraction: 0.86) : nil,
            value: stepTargetSlot
        )
        .zIndex(settlingStepId == "__main__" ? 90 : 0)
        .simultaneousGesture(
            DragGesture(minimumDistance: 9, coordinateSpace: .named("todoListSpace"))
                .onChanged { value in
                    guard !isEditingTitle, !isMainCompleting, !isMainDeletingSlash, draggingStepId == nil, onCardDragChanged != nil else { return }
                    didJustDragCard = true
                    onCardDragChanged?(value.location.y, value.startLocation.y, value.translation.width)
                }
                .onEnded { _ in
                    guard onCardDragEnded != nil else { return }
                    onCardDragEnded?()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        didJustDragCard = false
                    }
                }
        )
        .contextMenu {
            Button("添加串行子任务") { openInsertComposer(at: .afterMain, preferredRelation: .serial) }
            Button("添加并行任务") { openInsertComposer(at: .afterMain, preferredRelation: .parallel) }
            if !item.subtasks.isEmpty {
                Button(isTreeCollapsed ? "展开下属任务" : "收起下属任务") {
                    TaskHaptics.toggleFold()
                    if !isTreeCollapsed && isExpanded {
                        isExpanded = false
                    }
                    isTreeCollapsed.toggle()
                }
            }
            Divider()
            Button(isExpanded ? "收起备注" : "打开线程备注") {
                if !isExpanded {
                    insertAnchor = item.subtasks.isEmpty ? .afterMain : .notesOnly
                    didManuallyOverrideRelation = false
                }
                isExpanded.toggle()
            }
            Button("修改主任务") { startInlineTitleEdit() }
            if !item.isCompleted {
                Menu("定时提醒") {
                    Button("5 分钟后") { todoStore.setReminder(for: item, at: Date().addingTimeInterval(5 * 60)) }
                    Button("15 分钟后") { todoStore.setReminder(for: item, at: Date().addingTimeInterval(15 * 60)) }
                    Button("30 分钟后") { todoStore.setReminder(for: item, at: Date().addingTimeInterval(30 * 60)) }
                    Button("1 小时后") { todoStore.setReminder(for: item, at: Date().addingTimeInterval(60 * 60)) }
                    Divider()
                    Button("自定义时间…") { showMainReminderPopover = true }
                    if item.reminderAt != nil {
                        Divider()
                        Button("清除提醒", role: .destructive) { todoStore.setReminder(for: item, at: nil) }
                    }
                }
            }
            if let plan = splittableMainPlan {
                Button("智能拆分为 \(plan.totalCount) 步\(plan.primaryKind.label)") {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        todoStore.splitMainItem(item, using: plan)
                    }
                }
            }
            Menu("移动到项目") {
                Button(RecentProjectsStore.globalPlanName) {
                    todoStore.updateProject(item, projectName: RecentProjectsStore.globalPlanName, projectPath: nil)
                }
                if !recentProjects.isEmpty {
                    Divider()
                    ForEach(recentProjects) { proj in
                        Button(proj.name) {
                            todoStore.updateProject(item, projectName: proj.name, projectPath: proj.path)
                            RecentProjectsStore.shared.recordUsage(projectName: proj.name)
                        }
                    }
                }
            }
            Button(item.isPinned ? "取消置顶" : "置顶高优") { todoStore.togglePinned(item) }
            Button("复制计划") { onCopy() }
            Divider()
            Button("删除", role: .destructive) { triggerMainDeleteSlash() }
        }
    }

    // MARK: - 2. Linked Steps (Insertable After ANY Task) + Smart Inline Composer

    private var shouldShowComposerAtEnd: Bool {
        guard isExpanded else { return false }
        switch insertAnchor {
        case .atEnd:
            return true
        case .afterMain, .notesOnly:
            return false
        case .afterStep(let id):
            return !item.subtasks.contains(where: { $0.id == id })
        }
    }

    private func splittablePlanBanner(_ plan: ParsedTaskPlan) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(plan.primaryKind == .serial ? TerminalColors.amber : TerminalColors.blue)
                .frame(width: 5, height: 5)
            Text("检测到可拆分为 \(plan.totalCount) 步\(plan.primaryKind.label)")
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.6))
            Spacer()
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    isTreeCollapsed = false
                    todoStore.splitMainItem(item, using: plan)
                }
            } label: {
                Text("一键拆分")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(plan.primaryKind == .serial ? TerminalColors.amber : TerminalColors.blue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((plan.primaryKind == .serial ? TerminalColors.amber : TerminalColors.blue).opacity(0.14))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .padding(.leading, 9)
        .padding(.top, 2)
        .padding(.bottom, 2.5)
    }

    private var threadNotesField: some View {
        HStack(spacing: 6) {
            Image(systemName: "note.text")
                .font(.system(size: 10))
                .foregroundColor(draftNotes.isEmpty ? .white.opacity(0.28) : TerminalColors.amber.opacity(0.75))

            TextField("线程备注（自动保存）…", text: $draftNotes)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.78))
                .focused($isNotesFocused)
                .onChange(of: draftNotes) { _, newValue in
                    if notesLoadedForId == item.id {
                        todoStore.updateNotes(item, notes: newValue)
                    }
                }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.028))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .padding(.leading, 9)
        .padding(.top, 2)
    }

    private func makeLinkedStepRow(
        step: PersonalSubtask,
        isIndentedFromPrev: Bool,
        isNextUp: Bool,
        subCount: Int,
        isSubtreeCollapsed: Bool
    ) -> some View {
        LinkedStepRow(
            step: step,
            leadingIndent: leadingIndent(for: step),
            isIndentedFromPrev: isIndentedFromPrev,
            isNextSerialUp: isNextUp,
            subtreeChildCount: subCount,
            isSubtreeCollapsed: isSubtreeCollapsed,
            isDragging: draggingStepId == step.id,
            suppressTap: didJustDragStep || draggingStepId != nil,
            onToggleSubtreeCollapse: {
                if isSubtreeCollapsed {
                    collapsedStepIds.remove(step.id)
                } else {
                    collapsedStepIds.insert(step.id)
                }
            },
            onStepDragChanged: { loc, startLoc in
                handleStepDragChanged(originStepId: step.id, location: loc, startLocation: startLoc)
            },
            onStepDragEnded: {
                handleStepDragEnded()
            },
            onToggleComplete: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    todoStore.toggleSubtask(in: item, subtaskId: step.id)
                }
            },
            onToggleRelation: {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    todoStore.toggleSubtaskRelation(in: item, subtaskId: step.id)
                }
            },
            onAdjustIndent: { delta in
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    todoStore.adjustSubtaskIndent(in: item, subtaskId: step.id, delta: delta)
                }
            },
            onInsertAfter: { preferred in
                TaskHaptics.toggleFold()
                openInsertComposer(at: .afterStep(step.id), preferredRelation: preferred)
            },
            onDetachToMain: {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    todoStore.detachSubtaskToMain(step.id, from: item.id)
                }
            },
            onUpdateTitle: { newTitle in
                todoStore.updateSubtaskTitle(in: item, subtaskId: step.id, title: newTitle)
            },
            onUpdateHarness: { h in
                todoStore.updateSubtaskHarness(in: item, subtaskId: step.id, harness: h)
            },
            onSetReminder: { date in
                todoStore.setSubtaskReminder(in: item, subtaskId: step.id, at: date)
            },
            onDelete: {
                withAnimation(.easeOut(duration: 0.15)) {
                    if insertAnchor == .afterStep(step.id) {
                        insertAnchor = .afterMain
                    }
                    collapsedStepIds.remove(step.id)
                    todoStore.deleteSubtask(in: item, subtaskId: step.id)
                }
            }
        )
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("todoListSpace"))
        } action: { frame in
            if draggingStepId == nil {
                stepFrameCache.frames[step.id] = frame
            }
        }
        .padding(.bottom, 2)
    }

    private var linkedStepsList: some View {
        let steps = item.subtasks
        let visibleSet = Set(visibleStepIndices(in: steps).map { steps[$0].id })

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                let isStepVisible = visibleSet.contains(step.id)
                let prevLevel = (idx == 0) ? 0 : steps[idx - 1].indentLevel
                let isIndentedFromPrev = step.indentLevel > prevLevel
                let isNextUp = (step.id == firstUncompletedSerialId)
                let subCount = childSubtreeCount(at: idx, in: steps)
                let isSubtreeCollapsed = collapsedStepIds.contains(step.id)

                Group {
                    if step.indentLevel >= 1 {
                        SmoothAccordion(isExpanded: isStepVisible, unclipWhenSettled: true) {
                            makeLinkedStepRow(
                                step: step,
                                isIndentedFromPrev: isIndentedFromPrev,
                                isNextUp: isNextUp,
                                subCount: subCount,
                                isSubtreeCollapsed: isSubtreeCollapsed
                            )
                        }
                    } else {
                        makeLinkedStepRow(
                            step: step,
                            isIndentedFromPrev: isIndentedFromPrev,
                            isNextUp: isNextUp,
                            subCount: subCount,
                            isSubtreeCollapsed: isSubtreeCollapsed
                        )
                    }
                }
                .offset(
                    x: draggingStepId == step.id ? CGFloat(stepPreviewIndentDelta) * 16 : 0,
                    y: visualOffsetForStep(step.id)
                )
                .transaction { tx in
                    if draggingStepId == step.id {
                        tx.animation = nil
                    }
                }
                .animation(
                    draggingStepId != nil && draggingStepId != step.id
                        ? .interactiveSpring(response: 0.22, dampingFraction: 0.86)
                        : nil,
                    value: stepTargetSlot
                )
                .scaleEffect(draggingStepId == step.id ? 1.015 : 1.0)
                .zIndex((draggingStepId == step.id || settlingStepId == step.id) ? 95 : 0)

                // Inline composer anchored directly below THIS step (zero SmoothAccordion overhead when closed)
                if isExpanded && insertAnchor == .afterStep(step.id) {
                    inlineStepComposer
                        .padding(.bottom, 2.5)
                        .transition(.opacity)
                }
            }
        }
        .padding(.trailing, 9)
        .padding(.bottom, (isExpanded && insertAnchor == .notesOnly) ? 2 : 5)
    }

    private var inlineStepComposer: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "circle")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.32))

                TextField(
                    "添加任务，回车连加（创建后可直接拖动调层级）…",
                    text: $newStepText
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundColor(.white)
                .focused($isNewStepFocused)
                .onSubmit {
                    submitNewStep()
                }

                Menu {
                    Button("继承主任务") { newStepHarness = nil }
                    Divider()
                    Button("Claude") { newStepHarness = .claudeCode }
                    Button("AGY") { newStepHarness = .antigravity }
                    Button("Codex") { newStepHarness = .codex }
                } label: {
                    Text(newStepHarness?.shortBadge ?? "工具")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(newStepHarness?.accentColor ?? .white.opacity(0.38))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background((newStepHarness?.accentColor ?? .white).opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.055))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7))

            if liveChildPlan.isMultiStep && !disableChildAutoSplit {
                HStack(spacing: 6) {
                    Text("回车将自动拆分 \(liveChildPlan.steps.count) 条任务")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer()
                    Button("按单条") {
                        disableChildAutoSplit = true
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.45))
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.leading, composerLeadingIndent)
        .padding(.vertical, 2)
    }

    private func relationToggleButton(_ relation: StepRelation) -> some View {
        let selected = newStepRelation == relation
        let tint: Color = relation == .serial ? TerminalColors.amber : TerminalColors.blue
        return Button {
            didManuallyOverrideRelation = true
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                newStepRelation = relation
            }
            isNewStepFocused = true
        } label: {
            Text(relation.label)
                .font(.system(size: 10, weight: selected ? .semibold : .medium))
                .foregroundColor(selected ? tint : .white.opacity(0.45))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(selected ? tint.opacity(0.18) : Color.clear)
                .overlay(
                    Capsule()
                        .strokeBorder(selected ? tint.opacity(0.35) : Color.clear, lineWidth: 0.7)
                )
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Linked Step Row (Pure Indentation, Insert After Any Step, Hover Toggle, Tab/Shift+Tab)

struct LinkedStepRow: View {
    let step: PersonalSubtask
    let leadingIndent: CGFloat
    let isIndentedFromPrev: Bool
    let isNextSerialUp: Bool
    let subtreeChildCount: Int
    let isSubtreeCollapsed: Bool
    let isDragging: Bool
    let suppressTap: Bool
    let onToggleSubtreeCollapse: () -> Void
    let onStepDragChanged: (CGPoint, CGPoint) -> Void
    let onStepDragEnded: () -> Void
    let onToggleComplete: () -> Void
    let onToggleRelation: () -> Void
    let onAdjustIndent: (Int) -> Void
    let onInsertAfter: (StepRelation?) -> Void
    let onDetachToMain: () -> Void
    let onUpdateTitle: (String) -> Void
    let onUpdateHarness: (AgentHarness?) -> Void
    let onSetReminder: (Date?) -> Void
    let onDelete: () -> Void

    @State private var isHovered = false
    @State private var showStepReminderPopover = false
    @State private var isEditing = false
    @State private var cancelledByEscape = false
    @State private var draftTitle = ""
    @FocusState private var isFocused: Bool
    @State private var editKeyMonitor: Any? = nil
    @State private var lastSingleTapAt: Date = .distantPast
    @State private var didToggleOnSingleTap = false

    // Tactile hold-to-complete sweep/sparkle/sheen/slash & hold-to-delete sweep/shake/slash animations for Child Step
    @State private var stepCompleteProgress: CGFloat = 0
    @State private var isStepCompleting = false
    @State private var stepCompleteBurst: CGFloat = 0
    @State private var stepCompleteStrike: CGFloat = 0
    @State private var stepCompleteSheen: CGFloat = 0
    @State private var stepCompleteBadge: CGFloat = 0
    @State private var stepCelebrationPop = false
    @State private var stepRewardEvent: TaskRewardEvent? = nil
    @State private var stepCompleteToken: Int = 0
    @State private var stepPendingCompletionId: UUID? = nil

    @State private var stepDeleteProgress: CGFloat = 0
    @State private var isStepDeletingSlash = false
    @State private var stepDeleteStrike: CGFloat = 0
    @State private var stepDeleteShakeX: CGFloat = 0
    @State private var isStepDeleteDismissing = false
    @State private var stepHoldHint: HoldActionHint? = nil
    @State private var stepHintToken: Int = 0

    private var stepRowScale: CGFloat {
        if isStepDeleteDismissing { return 0.95 }
        if stepCelebrationPop { return 1.018 }
        if stepCompleteProgress > 0.01 && !isStepCompleting { return 0.992 }
        if stepDeleteProgress > 0.01 && !isStepDeletingSlash { return 0.992 }
        return 1.0
    }

    private var checkboxColor: Color {
        if step.isCompleted || isStepCompleting { return TerminalColors.green }
        if isNextSerialUp { return TerminalColors.amber.opacity(0.75) }
        if !isIndentedFromPrev { return TerminalColors.blue.opacity(0.68) }
        return .white.opacity(0.36)
    }

    private var relationTint: Color {
        isIndentedFromPrev ? TerminalColors.amber : TerminalColors.blue
    }

    private var relationDisplayLabel: String {
        isIndentedFromPrev ? "串行" : "并行"
    }

    private func startStepInlineEdit() {
        guard !suppressTap && !isDragging && !isStepDeletingSlash && !isStepCompleting else { return }
        cancelledByEscape = false
        draftTitle = step.title
        isEditing = true
        TaskHaptics.toggleFold()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            NSApp.activate(ignoringOtherApps: true)
            isFocused = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            if isEditing && !isFocused {
                isFocused = true
            }
        }
    }

    private func cancelStepCompletionAnimation(cancelCelebration: Bool) {
        stepCompleteToken += 1
        if let pendingId = stepPendingCompletionId {
            TodoStore.shared.unregisterPendingCompletion(pendingId)
            stepPendingCompletionId = nil
        }
        withAnimation(.easeOut(duration: 0.16)) {
            isStepCompleting = false
            stepCompleteProgress = 0
            stepCompleteBurst = 0
            stepCompleteStrike = 0
            stepCompleteSheen = 0
            stepCompleteBadge = 0
            stepCelebrationPop = false
            stepRewardEvent = nil
        }
        if cancelCelebration {
            TaskRewardEngine.shared.cancelCelebration(rollbackLastReward: true)
            TaskHaptics.uncheck()
        }
    }

    private func triggerStepComplete(fromHold: Bool = false) {
        if step.isCompleted {
            onToggleComplete()
            return
        }
        guard !isStepCompleting && !isStepDeletingSlash else { return }

        stepCompleteToken += 1
        let token = stepCompleteToken

        stepHoldHint = nil
        isStepCompleting = true
        stepCompleteProgress = 1.0
        stepCompleteBurst = 0
        stepCompleteStrike = 0
        stepCompleteSheen = 0
        stepCompleteBadge = 0

        let reward = TaskRewardEngine.shared.recordCompletion(
            isPromotingNext: subtreeChildCount > 0,
            isThreadFinalClear: false,
            isPinned: false,
            isProjectCleared: false
        )
        stepRewardEvent = reward
        TaskHaptics.playReward(reward, fromHold: fromHold)

        let pendingId = TodoStore.shared.registerPendingCompletion(label: "完成子任务") {
            cancelStepCompletionAnimation(cancelCelebration: false)
        }
        stepPendingCompletionId = pendingId

        withAnimation(.spring(response: 0.22, dampingFraction: 0.56)) {
            stepCelebrationPop = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            guard stepCompleteToken == token else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                stepCelebrationPop = false
            }
        }
        withAnimation(.easeOut(duration: 0.80)) {
            stepCompleteBurst = 1.0
        }
        withAnimation(.easeOut(duration: 0.82)) {
            stepCompleteBadge = 1.0
        }
        withAnimation(.easeInOut(duration: 0.78)) {
            stepCompleteSheen = 1.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            guard stepCompleteToken == token else { return }
            withAnimation(.easeInOut(duration: 0.45)) {
                stepCompleteStrike = 1.0
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            guard stepCompleteToken == token else { return }
            TodoStore.shared.unregisterPendingCompletion(pendingId)
            if stepPendingCompletionId == pendingId {
                stepPendingCompletionId = nil
            }
            onToggleComplete()
            isStepCompleting = false
            stepCompleteProgress = 0
            stepCompleteBurst = 0
            stepCompleteStrike = 0
            stepCompleteSheen = 0
            stepCompleteBadge = 0
            stepCelebrationPop = false
            stepRewardEvent = nil
        }
    }

    private func triggerStepDeleteSlash() {
        guard !isStepDeletingSlash else { return }
        stepHoldHint = nil
        isStepDeletingSlash = true
        stepDeleteProgress = 1.0
        stepDeleteStrike = 0

        withAnimation(.easeOut(duration: 0.06)) { stepDeleteShakeX = 2.0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            withAnimation(.easeInOut(duration: 0.06)) { stepDeleteShakeX = -1.2 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeOut(duration: 0.08)) { stepDeleteShakeX = 0 }
        }

        withAnimation(.easeInOut(duration: 0.42)) {
            stepDeleteStrike = 1.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.44) {
            withAnimation(.easeInOut(duration: 0.26)) {
                isStepDeleteDismissing = true
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) {
            onDelete()
        }
    }

    private func flashStepHoldHint(_ hint: HoldActionHint) {
        stepHintToken += 1
        let token = stepHintToken
        withAnimation(.easeInOut(duration: 0.14)) {
            stepHoldHint = hint
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) {
            guard stepHintToken == token else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                stepHoldHint = nil
            }
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            // Hold-or-click step checkbox: smooth left-to-right green sweep + dual shockwave & confetti + spark slash
            HoldToCompleteCheckbox(
                isCompleted: step.isCompleted,
                isAnimatingComplete: isStepCompleting,
                burstProgress: stepCompleteBurst,
                celebrationColor: stepRewardEvent?.rarity.accentColor ?? TerminalColors.green,
                idleColor: checkboxColor,
                iconSize: 12,
                frameSize: 17,
                isPromotingNext: subtreeChildCount > 0,
                progress: $stepCompleteProgress,
                onShortTapWhenCompleted: { triggerStepComplete(fromHold: false) },
                onShortTapWhenActive: { flashStepHoldHint(.complete) },
                onCancelCompleting: { cancelStepCompletionAnimation(cancelCelebration: true) },
                onHoldComplete: { triggerStepComplete(fromHold: false) }
            )
            .help(step.isCompleted ? "点击取消完成" : "点击圆圈直接完成（长按标题可走进度条）")

            // Optional per-step harness tag
            if let harness = step.harness {
                Menu {
                    Button("Claude") { onUpdateHarness(.claudeCode) }
                    Button("AGY") { onUpdateHarness(.antigravity) }
                    Button("Codex") { onUpdateHarness(.codex) }
                    Divider()
                    Button("继承主任务") { onUpdateHarness(nil) }
                } label: {
                    Text(harness.shortBadge)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(harness.accentColor)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(harness.accentColor.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if isEditing {
                TextField("修改任务（Tab 缩进 / Shift+Tab 齐头）…", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white)
                    .focused($isFocused)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .onSubmit {
                        onUpdateTitle(draftTitle)
                        isEditing = false
                    }
                    .onExitCommand {
                        cancelledByEscape = true
                        isEditing = false
                    }
                    .onChange(of: isFocused) { oldFocused, newFocused in
                        if newFocused {
                            installEditKeyMonitor()
                        } else {
                            removeEditKeyMonitor()
                            if oldFocused && isEditing && !cancelledByEscape {
                                onUpdateTitle(draftTitle)
                                isEditing = false
                            }
                        }
                    }
            } else {
                Text(step.title)
                    .font(.system(size: 11.5))
                    .foregroundColor(
                        isStepDeletingSlash
                            ? Color.red.opacity(0.62)
                            : ((step.isCompleted || isStepCompleting) ? .white.opacity(0.32) : .white.opacity(0.86))
                    )
                    .strikethrough(step.isCompleted)
                    .lineLimit(2)
                    .overlay {
                        if isStepCompleting {
                            AnimatedStrikethroughOverlay(
                                progress: stepCompleteStrike,
                                color: (stepRewardEvent?.rarity.accentColor ?? TerminalColors.green).opacity(0.95),
                                lineWidth: 1.5,
                                glowRadius: 2.8
                            )
                        } else if isStepDeletingSlash {
                            AnimatedStrikethroughOverlay(
                                progress: stepDeleteStrike,
                                color: Color.red.opacity(0.95),
                                lineWidth: 1.6,
                                glowRadius: 3.2
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 3.5)
                    .contentShape(Rectangle())
                    .overlay {
                        RowTitleInteractionOverlay(
                            isHoldEnabled: !step.isCompleted && !isStepCompleting && !isStepDeletingSlash && !isDragging,
                            holdDuration: 2.0,
                            isPromotingNext: subtreeChildCount > 0,
                            onProgress: { p in
                                if p == 0 {
                                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                        stepCompleteProgress = 0
                                    }
                                } else {
                                    stepCompleteProgress = p
                                }
                            },
                            onHoldComplete: { triggerStepComplete(fromHold: true) },
                            onDoubleClick: {
                                if didToggleOnSingleTap && Date().timeIntervalSince(lastSingleTapAt) < 0.50 {
                                    didToggleOnSingleTap = false
                                    lastSingleTapAt = .distantPast
                                    onToggleSubtreeCollapse()
                                }
                                startStepInlineEdit()
                            },
                            onSingleTap: {
                                guard !suppressTap && !isDragging && !isStepCompleting && !isStepDeletingSlash else { return }
                                if subtreeChildCount > 0 {
                                    TaskHaptics.toggleFold()
                                    lastSingleTapAt = Date()
                                    didToggleOnSingleTap = true
                                    onToggleSubtreeCollapse()
                                }
                            }
                        )
                    }
            }

            // Right controls: hover-only [串行/并行] & ✕ appear to the LEFT so anchored ⌄ and '+' NEVER shift under the cursor!
            HStack(spacing: 3) {
                if let reminderAt = step.reminderAt, !step.isCompleted, !isStepCompleting, !isEditing {
                    ReminderBadgePill(
                        reminderAt: reminderAt,
                        isFired: step.reminderFired,
                        compact: true
                    ) {
                        showStepReminderPopover = true
                    }
                    .popover(isPresented: $showStepReminderPopover, arrowEdge: .bottom) {
                        ReminderPickerPopover(
                            currentReminder: step.reminderAt,
                            onSave: onSetReminder,
                            onDismiss: { showStepReminderPopover = false }
                        )
                    }
                } else if (isHovered || showStepReminderPopover) && !step.isCompleted && !isEditing && !isStepCompleting && !isStepDeletingSlash && stepDeleteProgress == 0 {
                    Button {
                        showStepReminderPopover = true
                    } label: {
                        Image(systemName: "bell")
                            .font(.system(size: 9.5))
                            .foregroundColor(showStepReminderPopover ? TerminalColors.amber : .white.opacity(0.42))
                            .frame(width: 17, height: 17)
                    }
                    .buttonStyle(.plain)
                    .help("设置子任务定时提醒")
                    .popover(isPresented: $showStepReminderPopover, arrowEdge: .bottom) {
                        ReminderPickerPopover(
                            currentReminder: step.reminderAt,
                            onSave: onSetReminder,
                            onDismiss: { showStepReminderPopover = false }
                        )
                    }
                }

                if isStepCompleting {
                    CompletionFloatingBadge(
                        text: stepRewardEvent?.rowBadgeText ?? (subtreeChildCount > 0 ? "✓ 下一项顶上" : "✓ 完成"),
                        accentColor: stepRewardEvent?.rarity.accentColor ?? TerminalColors.green,
                        progress: stepCompleteBadge
                    )
                } else if let hint = stepHoldHint, !isEditing {
                    Text(hint.text)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(hint.color.opacity(0.92))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(hint.color.opacity(0.15))
                        .clipShape(Capsule())
                        .transition(.opacity)
                }

                if (isHovered || stepDeleteProgress > 0 || isStepDeletingSlash || stepHoldHint == .delete) && !isEditing {
                    Button(action: onToggleRelation) {
                        Text(relationDisplayLabel)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(relationTint.opacity(0.88))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(relationTint.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .opacity((stepDeleteProgress > 0 || isStepDeletingSlash) ? 0.2 : 1.0)
                    .allowsHitTesting(stepDeleteProgress == 0 && !isStepDeletingSlash)
                    .help(isIndentedFromPrev ? "当前串行，点击转为与上一条齐头并行" : "当前并行，点击向右缩进为串行")

                    HoldToDeleteButton(
                        iconName: "xmark",
                        iconSize: 9.5,
                        frameSize: 18,
                        progress: $stepDeleteProgress,
                        onShortTap: { flashStepHoldHint(.delete) },
                        onHoldComplete: triggerStepDeleteSlash
                    )
                }

                if subtreeChildCount > 0 && !isEditing {
                    Button {
                        TaskHaptics.toggleFold()
                        onToggleSubtreeCollapse()
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7.5, weight: .bold))
                                .rotationEffect(.degrees(isSubtreeCollapsed ? -90 : 0))
                                .animation(.spring(response: 0.26, dampingFraction: 0.88), value: isSubtreeCollapsed)
                            if isSubtreeCollapsed {
                                Text("\(subtreeChildCount)")
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                            }
                        }
                        .foregroundColor(.white.opacity(isSubtreeCollapsed ? 0.65 : (isHovered ? 0.6 : 0.26)))
                        .padding(.horizontal, isSubtreeCollapsed ? 5 : 4)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(isSubtreeCollapsed ? 0.1 : (isHovered ? 0.05 : 0)))
                        .clipShape(Capsule())
                        .animation(.spring(response: 0.24, dampingFraction: 0.90), value: isSubtreeCollapsed)
                    }
                    .buttonStyle(.plain)
                    .help(isSubtreeCollapsed ? "展开下属 \(subtreeChildCount) 条任务" : "收起下属任务")
                }

                if !isEditing {
                    Button {
                        onInsertAfter(.serial)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(isHovered ? 0.82 : 0.26))
                            .frame(width: 18, height: 18)
                            .background(Color.white.opacity(isHovered ? 0.08 : 0))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("为此任务添加子任务（默认串行，Tab 切并行）")
                }
            }
        }
        .padding(.leading, leadingIndent)
        .padding(.trailing, 0)
        .padding(.vertical, isEditing ? 3.5 : 0)
        .contentShape(Rectangle())
        .background(alignment: .leading) {
            // Python-style vertical indent guides (drawn ONLY for indented levels >= 1, never cutting level-0 circles!)
            if step.indentLevel >= 1 && !isDragging {
                ZStack(alignment: .leading) {
                    ForEach(0 ..< min(step.indentLevel, 4), id: \.self) { level in
                        Rectangle()
                            .fill(Color.white.opacity(0.085))
                            .frame(width: 1)
                            .padding(.leading, 17.5 + CGFloat(level) * 16)
                    }
                }
            }
        }
        .background(
            RowProgressWashBackground(
                completeProgress: stepCompleteProgress,
                isCompleteSlashing: isStepCompleting,
                completeSheenProgress: stepCompleteSheen,
                deleteProgress: stepDeleteProgress,
                isDeleteSlashing: isStepDeletingSlash,
                cornerRadius: 6
            )
        )
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isDragging ? Color.white.opacity(0.11) : (isHovered ? Color.white.opacity(0.05) : Color.clear))
                .shadow(
                    color: isDragging ? .black.opacity(0.35) : .clear,
                    radius: isDragging ? 6 : 0,
                    y: isDragging ? 2 : 0
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isDragging ? Color.white.opacity(0.24) : Color.clear, lineWidth: 0.8)
        )
        .opacity(isStepDeleteDismissing ? 0 : 1)
        .offset(x: isStepDeleteDismissing ? 16 : stepDeleteShakeX)
        .scaleEffect(stepRowScale)
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: stepRowScale)
        .simultaneousGesture(
            DragGesture(minimumDistance: 9, coordinateSpace: .named("todoListSpace"))
                .onChanged { value in
                    guard !isEditing, !isStepCompleting, !isStepDeletingSlash else { return }
                    onStepDragChanged(value.location, value.startLocation)
                }
                .onEnded { _ in
                    guard !isEditing else { return }
                    onStepDragEnded()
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
        .onDisappear {
            if let pendingId = stepPendingCompletionId {
                TodoStore.shared.unregisterPendingCompletion(pendingId)
                stepPendingCompletionId = nil
            }
            removeEditKeyMonitor()
        }
        .contextMenu {
            Button("在下方插入并行任务") { onInsertAfter(.parallel) }
            Button("在下方插入串行任务") { onInsertAfter(.serial) }
            Divider()
            Button(isIndentedFromPrev ? "改为并行任务（向左齐头）" : "改为串行下一任务（向右缩进）") {
                onToggleRelation()
            }
            if step.indentLevel > 0 {
                Button("减少一级缩进 (Shift+Tab)") { onAdjustIndent(-1) }
            }
            Button("独立为主任务卡片") { onDetachToMain() }
            if subtreeChildCount > 0 {
                Button(isSubtreeCollapsed ? "展开下属任务" : "收起下属任务") { onToggleSubtreeCollapse() }
            }
            Menu("指定工具") {
                Button("Claude") { onUpdateHarness(.claudeCode) }
                Button("AGY") { onUpdateHarness(.antigravity) }
                Button("Codex") { onUpdateHarness(.codex) }
                Divider()
                Button("继承主任务") { onUpdateHarness(nil) }
            }
            Button("编辑文字") {
                cancelledByEscape = false
                draftTitle = step.title
                isEditing = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { isFocused = true }
            }
            if !step.isCompleted {
                Menu("定时提醒") {
                    Button("5 分钟后") { onSetReminder(Date().addingTimeInterval(5 * 60)) }
                    Button("15 分钟后") { onSetReminder(Date().addingTimeInterval(15 * 60)) }
                    Button("30 分钟后") { onSetReminder(Date().addingTimeInterval(30 * 60)) }
                    Button("1 小时后") { onSetReminder(Date().addingTimeInterval(60 * 60)) }
                    Divider()
                    Button("自定义时间…") { showStepReminderPopover = true }
                    if step.reminderAt != nil {
                        Divider()
                        Button("清除提醒", role: .destructive) { onSetReminder(nil) }
                    }
                }
            }
            Divider()
            Button("删除", role: .destructive) { triggerStepDeleteSlash() }
        }
    }

    private func installEditKeyMonitor() {
        removeEditKeyMonitor()
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.hasMarkedText() {
                return event
            }
            if event.keyCode == 48 {
                let isShift = event.modifierFlags.contains(.shift)
                DispatchQueue.main.async {
                    if isShift {
                        onAdjustIndent(-1)
                    } else {
                        onToggleRelation()
                    }
                }
                return nil
            }
            return event
        }
    }

    private func removeEditKeyMonitor() {
        if let monitor = editKeyMonitor {
            NSEvent.removeMonitor(monitor)
            editKeyMonitor = nil
        }
    }
}
