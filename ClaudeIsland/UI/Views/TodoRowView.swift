//
//  TodoRowView.swift
//  VibeNotchMulti
//
//  3-Tier Hierarchy + Per-Topic & Per-Task Stretchable Live Notes:
//  - Tier 0 [标题 / 主题]: Clicking (聚焦) opens/collapses 主题备注 by default; ONLY completing 标题 enters「已完成」;
//      clicking「+ 主任务」appends a level-0 主任务 at the very bottom (最后一个).
//  - Tier 1 [题目下的主任务] (indentLevel == 0): No 串/并行 badge; supports independent Task Notes +「+并行 / +串行」auto-indented children.
//  - Tier 2+ [小任务 / 子任务] (indentLevel >= 1): Auto-indented, clickable [∥并行 / ↳串行] badge, independent Task Notes,
//      and ALSO supports「+并行 / +串行」to add deeper auto-indented sub-tasks!
//  - ExpandableNoteBox: Ready-to-type anytime (live auto-save), collapsible via SmoothAccordion, auto-grows with multi-line text,
//      AND supports click/drag vertical height stretching without interfering with any drag/complete/edit operations!
//

import AppKit
import SwiftUI

enum CardDropEdge: Equatable {
    case top
    case bottom
}

/// Crisp Star-Cat lavender-sky insertion indicator line (zero layout height; overlay-only).
struct BlueInsertionLine: View {
    static let accentBlue = TerminalColors.catLavender

    var leadingInset: CGFloat = 6
    var trailingInset: CGFloat = 6

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(Self.accentBlue)
                .frame(width: 6, height: 6)
                .shadow(color: Self.accentBlue.opacity(0.75), radius: 3)

            Rectangle()
                .fill(Self.accentBlue)
                .frame(height: 2)
                .shadow(color: Self.accentBlue.opacity(0.60), radius: 2.5)
        }
        .padding(.leading, max(0, leadingInset - 3))
        .padding(.trailing, trailingInset)
        .allowsHitTesting(false)
    }
}

enum CardDropHighlight: Equatable {
    case appendMainTaskFromCard
    case appendMainTaskFromExternalStep

    var bannerText: String {
        switch self {
        case .appendMainTaskFromCard:
            return "＋ 归入此标题（作为最后一个主任务）"
        case .appendMainTaskFromExternalStep:
            return "＋ 移入此标题（作为最后一个主任务）"
        }
    }
}

private enum HoldActionHint: Equatable {
    case completeTitle
    case completeTask
    case delete

    var text: String {
        switch self {
        case .completeTitle: return "点圆圈完成整个标题 · 双击改标题"
        case .completeTask: return "点圆圈完成 · 双击改字"
        case .delete: return "长按或 ⌥点击删除"
        }
    }

    var color: Color {
        switch self {
        case .completeTitle, .completeTask: return TerminalColors.green
        case .delete: return .red
        }
    }
}

/// Crisp 6-dot drag handle that starts drag immediately (`minimumDistance: 2`) with zero hold-to-complete conflict.
struct DragGripDots: View {
    var opacity: Double = 0.32

    var body: some View {
        VStack(spacing: 2.2) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 2.2) {
                    Circle().frame(width: 2.1, height: 2.1)
                    Circle().frame(width: 2.1, height: 2.1)
                }
            }
        }
        .foregroundColor(.white.opacity(opacity))
        .frame(width: 12, height: 18)
        .contentShape(Rectangle())
    }
}

/// Compact clickable preview pill shown when an item has non-empty notes and its note box is currently collapsed.
struct NoteCollapsedPreviewPill: View {
    let notes: String
    var maxChars: Int = 9
    let onExpand: () -> Void

    private var snippet: String {
        let firstLine = notes
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? ""
        if firstLine.count <= maxChars {
            return firstLine
        }
        return String(firstLine.prefix(maxChars)) + "…"
    }

    var body: some View {
        Button(action: onExpand) {
            HStack(spacing: 3) {
                Image(systemName: "note.text")
                    .font(.system(size: 8.5, weight: .semibold))
                if !snippet.isEmpty {
                    Text(snippet)
                        .font(.system(size: 9, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundColor(TerminalColors.amber.opacity(0.92))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(TerminalColors.amber.opacity(0.12))
            .overlay(
                Capsule().strokeBorder(TerminalColors.amber.opacity(0.28), lineWidth: 0.6)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("备注：\(notes)\n（点击展开编辑，右键可一键复制）")
        .contextMenu {
            Button("复制本行备注") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(notes, forType: .string)
                TaskHaptics.toggleFold()
            }
            Button("展开编辑备注") {
                onExpand()
            }
        }
    }
}

/// Ready-to-type, auto-saving, stretchable & collapsible note box used for BOTH 主题 (Topic) and 任务 (Task).
/// Completely isolated from row drag & hold gestures so normal operations are 100% unaffected.
struct ExpandableNoteBox: View {
    let placeholder: String
    let committedNotes: String
    var persistHeightKey: String? = nil
    var autoFocusToken: Int = 0
    let onCommitChange: (String) -> Void
    let onCollapse: () -> Void

    @State private var draft: String = ""
    @State private var customMinHeight: CGFloat = 18
    @State private var dragStartHeight: CGFloat? = nil
    @State private var isHovered: Bool = false
    @State private var didJustCopy: Bool = false
    @FocusState private var isFocused: Bool
    @State private var noteKeyMonitor: Any? = nil

    private var hasContent: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func copyAllNotes() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? committedNotes : draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        TaskHaptics.toggleFold()
        didJustCopy = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            didJustCopy = false
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 1)
                .fill(TerminalColors.amber.opacity(isFocused ? 0.85 : (hasContent ? 0.55 : 0.25)))
                .frame(width: 2)
                .padding(.vertical, 1.5)

            Image(systemName: "note.text")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(hasContent ? TerminalColors.amber.opacity(0.85) : .white.opacity(0.32))
                .padding(.top, 3)

            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.88))
                .lineLimit(customMinHeight > 40 ? (2...14) : (1...7))
                .focused($isFocused)
                .frame(maxWidth: .infinity, minHeight: customMinHeight, alignment: .topLeading)
                .onChange(of: draft) { _, newValue in
                    onCommitChange(newValue)
                }

            // Right-side copy, stretch & collapse controls
            HStack(spacing: 2) {
                if hasContent {
                    Button(action: copyAllNotes) {
                        Image(systemName: didJustCopy ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(didJustCopy ? TerminalColors.green : .white.opacity(isHovered ? 0.72 : 0.34))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(didJustCopy ? "已复制本行备注" : "一键复制本行全部备注（框内也支持选中 + ⌘C）")
                }

                // Click to toggle tall/compact, or drag vertically to freely stretch/shrink height!
                Image(systemName: "arrow.up.and.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(.white.opacity(isHovered || dragStartHeight != nil ? 0.55 : 0.24))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
                    .help("上下拖动可自由拉伸备注高度（点击切换紧凑/加高）")
                    .onTapGesture {
                        TaskHaptics.toggleFold()
                        let nextHeight: CGFloat = customMinHeight > 36 ? 18 : 68
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                            customMinHeight = nextHeight
                        }
                        if let key = persistHeightKey {
                            TodoFoldStateStore.shared.setSavedNoteHeight(nextHeight, for: key)
                        }
                    }
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                let base = dragStartHeight ?? customMinHeight
                                if dragStartHeight == nil {
                                    dragStartHeight = base
                                }
                                customMinHeight = min(220, max(18, base + value.translation.height))
                            }
                            .onEnded { _ in
                                dragStartHeight = nil
                                if let key = persistHeightKey {
                                    TodoFoldStateStore.shared.setSavedNoteHeight(customMinHeight, for: key)
                                }
                            }
                    )

                Button {
                    TaskHaptics.toggleFold()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    onCollapse()
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(.white.opacity(isHovered ? 0.68 : 0.32))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("收起本行备注")
            }
            .padding(.top, 1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isFocused ? TerminalColors.catCardGlassStrong : TerminalColors.catCardGlassSubtle)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(
                    isFocused
                        ? TerminalColors.catLavender.opacity(0.55)
                        : (hasContent ? TerminalColors.amber.opacity(0.28) : TerminalColors.catCardBorder),
                    lineWidth: 0.75
                )
        )
        .onHover { hovering in
            if hovering {
                guard !ScrollActivityTracker.shared.isScrolling else { return }
                if !isHovered { isHovered = true }
            } else if isHovered {
                isHovered = false
            }
        }
        .onAppear {
            draft = committedNotes
            if let key = persistHeightKey {
                customMinHeight = TodoFoldStateStore.shared.savedNoteHeight(for: key, defaultHeight: 18)
            }
            if autoFocusToken > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    isFocused = true
                }
            }
        }
        .onChange(of: committedNotes) { _, newCommitted in
            if !isFocused && draft != newCommitted {
                draft = newCommitted
            }
        }
        .onChange(of: autoFocusToken) { _, newToken in
            guard newToken > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                isFocused = true
            }
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                installNoteKeyMonitor()
            } else {
                removeNoteKeyMonitor()
                TodoStore.shared.flushPendingSave()
            }
        }
        .onDisappear {
            removeNoteKeyMonitor()
            if draft != committedNotes {
                onCommitChange(draft)
            }
            TodoStore.shared.flushPendingSave()
        }
    }

    private func installNoteKeyMonitor() {
        removeNoteKeyMonitor()
        noteKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView else {
                return event
            }
            if tv.hasMarkedText() {
                return event
            }
            // Return (36):
            // - Shift+Return or Option+Return -> insert newline inside note!
            // - Plain Return -> cleanly finish editing (resign focus) without interfering with other shortcuts!
            if event.keyCode == 36 {
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if mods.contains(.shift) {
                    tv.insertNewlineIgnoringFieldEditor(nil)
                    return nil
                } else if !mods.contains(.option) {
                    DispatchQueue.main.async {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    return nil
                }
            }
            // Esc (53): unfocus note; if empty, also collapse cleanly
            if event.keyCode == 53 {
                DispatchQueue.main.async {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    if !hasContent {
                        onCollapse()
                    }
                }
                return nil
            }
            return event
        }
    }

    private func removeNoteKeyMonitor() {
        if let monitor = noteKeyMonitor {
            NSEvent.removeMonitor(monitor)
            noteKeyMonitor = nil
        }
    }
}

/// Pure static drop-slot target for Codex-style stationary drag-and-drop (no sibling movement!).
enum StaticDropTarget: Equatable {
    case none
    case insertBefore(index: Int)
    case insertAfter(index: Int)
    case nestInto(index: Int)
}

/// Pure, oscillation-proof drag reorder geometry engine.
enum DragReorderMath {
    /// Resolves a static insertion line or nest target against stationary `frozenFrames`
    /// without displacing any sibling views.
    static func resolveStaticDropSlot(
        cursorY: CGFloat,
        originRange: ClosedRange<Int>,
        frozenFrames: [CGRect],
        allowNest: Bool,
        groupKeys: [String]? = nil
    ) -> StaticDropTarget {
        guard !frozenFrames.isEmpty else { return .none }

        func isSameGroup(_ a: Int, _ b: Int) -> Bool {
            guard let keys = groupKeys, a >= 0, a < keys.count, b >= 0, b < keys.count else {
                return true
            }
            return keys[a] == keys[b]
        }

        func isNoOp(_ candidate: StaticDropTarget) -> Bool {
            switch candidate {
            case .none:
                return true
            case .nestInto(let idx):
                return originRange.contains(idx)
            case .insertBefore(let idx):
                if originRange.contains(idx) { return true }
                if idx == originRange.upperBound + 1 && isSameGroup(originRange.lowerBound, idx) {
                    return true
                }
                return false
            case .insertAfter(let idx):
                if originRange.contains(idx) { return true }
                if idx == originRange.lowerBound - 1 && isSameGroup(originRange.lowerBound, idx) {
                    return true
                }
                return false
            }
        }

        if cursorY < frozenFrames[0].minY {
            let candidate = StaticDropTarget.insertBefore(index: 0)
            return isNoOp(candidate) ? .none : candidate
        }

        let lastIdx = frozenFrames.count - 1
        if cursorY > frozenFrames[lastIdx].maxY {
            let candidate = StaticDropTarget.insertAfter(index: lastIdx)
            return isNoOp(candidate) ? .none : candidate
        }

        for i in frozenFrames.indices {
            let frame = frozenFrames[i]
            guard frame.height > 1 else { continue }
            if cursorY >= frame.minY && cursorY <= frame.maxY {
                if originRange.contains(i) {
                    return .none
                }
                let candidate: StaticDropTarget
                if allowNest {
                    let edge = min(16.0, max(7.0, frame.height * 0.30))
                    if cursorY < frame.minY + edge {
                        candidate = .insertBefore(index: i)
                    } else if cursorY > frame.maxY - edge {
                        candidate = .insertAfter(index: i)
                    } else {
                        candidate = .nestInto(index: i)
                    }
                } else {
                    candidate = cursorY < frame.midY ? .insertBefore(index: i) : .insertAfter(index: i)
                }
                return isNoOp(candidate) ? .none : candidate
            }

            if i + 1 < frozenFrames.count {
                let nextFrame = frozenFrames[i + 1]
                if cursorY > frame.maxY && cursorY < nextFrame.minY {
                    let midGap = (frame.maxY + nextFrame.minY) * 0.5
                    let primary: StaticDropTarget = cursorY <= midGap
                        ? .insertAfter(index: i)
                        : .insertBefore(index: i + 1)
                    if !isNoOp(primary) {
                        return primary
                    }
                    // When crossing a gap inside the same group next to origin, stay no-op;
                    // across distinct groups only trigger once cursor crosses into the other group's half.
                    return .none
                }
            }
        }

        return .none
    }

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
        let hysteresis: CGFloat = 18

        var idx = max(0, min(currentTargetIdx, frozenFrames.count - 1))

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
    /// 标题点击「+ 主任务」：默认放在最后一个，作为该题目下的主任务（level = 0，无串/并行）
    case mainTaskAtEnd(lastInsertedMainId: String?)
    /// 主任务或任意子任务点击「+并行 / +串行」：自动缩进（childLevel = parentLevel + 1），排在该父任务子树末尾
    case childUnderParent(parentId: String, lastInsertedSiblingId: String?, childLevel: Int)
}

struct TodoRow: View {
    let item: PersonalTodoItem
    @ObservedObject var todoStore: TodoStore
    @ObservedObject private var foldStore = TodoFoldStateStore.shared
    let recentProjects: [RecentProject]
    let isCopied: Bool
    var showProjectBadge: Bool = false
    var isDraggingCard: Bool = false
    var cardDropEdge: CardDropEdge? = nil
    var dropHighlight: CardDropHighlight? = nil
    var externalStepFloatingBanner: String? = nil
    var onCardDragChanged: ((CGPoint, CGPoint) -> Void)? = nil
    var onCardDragEnded: (() -> Void)? = nil
    var onStepExternalDragChanged: ((String, CGPoint?) -> Void)? = nil
    var onStepExternalDragEnded: ((String) -> Void)? = nil
    /// Controls inline task composer
    @Binding var isExpanded: Bool
    /// Controls THIS row's independent note box (persisted in TodoFoldStateStore)
    @Binding var isTopicNotesOpen: Bool
    @Binding var isTreeCollapsed: Bool
    let onCopy: () -> Void

    @State private var isHovered = false
    @State private var showMainReminderPopover = false
    @State private var topicNoteAutoFocusToken: Int = 0

    // Per-task note auto-focus tokens (open/closed state persisted in foldStore.openSubtaskNoteIds!)
    @State private var subtaskNoteAutoFocusTokens: [String: Int] = [:]

    // In-place 标题 edit
    @State private var isEditingTitle = false
    @State private var titleCancelled = false
    @State private var draftTitle = ""
    @FocusState private var isTitleFocused: Bool

    // Inline composer state
    @State private var insertAnchor: StepInsertAnchor = .mainTaskAtEnd(lastInsertedMainId: nil)
    @State private var newStepText = ""
    @State private var newStepHarness: AgentHarness? = nil
    @State private var disableChildAutoSplit = false
    @FocusState private var isNewStepFocused: Bool
    @State private var composerKeyMonitor: Any? = nil

    // Internal task drag state (Codex-style stationary ghost + blue insertion line)
    @State private var draggingStepId: String? = nil
    @State private var draggedSubtreeIds: Set<String> = []
    @State private var stepFrameCache = FrameCache()
    @State private var frozenVisibleStepIds: [String] = []
    @State private var frozenVisibleStepFrames: [CGRect] = []
    @State private var stepOriginRange: ClosedRange<Int> = 0...0
    @State private var stepDropTarget: StaticDropTarget = .none
    @State private var stepDropAnchorId: String? = nil
    @State private var stepDropEdge: CardDropEdge? = nil
    @State private var stepDropIndentLevel: Int = 0
    @State private var stepNestTargetId: String? = nil
    @State private var stepIndentDeltaPreview: Int = 0
    @State private var isDraggingStepExternally: Bool = false
    @State private var didJustDragCard: Bool = false
    @State private var didJustDragStep: Bool = false
    @State private var lastSingleTapAt: Date = .distantPast
    @State private var lastSingleTapRevert: (() -> Void)? = nil

    // Tactile completion & deletion states for 标题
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
        item.sourceHarness?.accentColor ?? Color.white.opacity(0.62)
    }

    private var splittableMainPlan: ParsedTaskPlan? {
        guard item.subtasks.isEmpty else { return nil }
        return TaskIntentParser.parseMainInput(item.title)
    }

    private var liveChildPlan: ParsedChildPlan {
        guard !newStepText.isEmpty else {
            return ParsedChildPlan(steps: [], detectedRelation: nil)
        }
        return TaskIntentParser.parseChildInput(newStepText, fallbackRelation: .serial)
    }

    /// Clean 2-char visual indentation per hierarchy level (`20pt` per level)
    private func leadingIndent(forLevel level: Int) -> CGFloat {
        let clamped = max(0, min(level, PersonalSubtask.maxIndentLevel))
        return 14 + CGFloat(clamped) * 20
    }

    private var composerTargetLevel: Int {
        switch insertAnchor {
        case .mainTaskAtEnd:
            return 0
        case .childUnderParent(_, _, let childLevel):
            return max(1, min(childLevel, PersonalSubtask.maxIndentLevel))
        }
    }

    private var isComposerAddingIndentedSubtask: Bool {
        composerTargetLevel >= 1
    }

    private func subtreeEndIndex(at startIdx: Int, in steps: [PersonalSubtask]) -> Int {
        guard startIdx >= 0 && startIdx < steps.count else { return startIdx }
        let base = steps[startIdx].indentLevel
        var end = startIdx
        while end + 1 < steps.count && steps[end + 1].indentLevel > base {
            end += 1
        }
        return end
    }

    private func childSubtreeCount(at idx: Int, in steps: [PersonalSubtask]) -> Int {
        max(0, subtreeEndIndex(at: idx, in: steps) - idx)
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
            if foldStore.isStepCollapsed(step.id) {
                hiddenAboveLevel = step.indentLevel
            }
        }
        return visible
    }

    private var inlineComposerAnchorStepId: String? {
        guard isExpanded else { return nil }
        let steps = item.subtasks
        guard case .childUnderParent(let parentId, let lastSibId, _) = insertAnchor else {
            return nil
        }
        if let sibId = lastSibId,
           let sIdx = steps.firstIndex(where: { $0.id == sibId }) {
            let endIdx = subtreeEndIndex(at: sIdx, in: steps)
            return steps[endIdx].id
        }
        if let pIdx = steps.firstIndex(where: { $0.id == parentId }) {
            let endIdx = subtreeEndIndex(at: pIdx, in: steps)
            return steps[endIdx].id
        }
        return nil
    }

    private var shouldShowComposerAtCardBottom: Bool {
        guard isExpanded else { return false }
        switch insertAnchor {
        case .mainTaskAtEnd:
            return true
        case .childUnderParent:
            return inlineComposerAnchorStepId == nil
        }
    }

    private var progressBadgeText: String {
        let total = item.subtasks.count
        let done = item.completedSubtaskCount
        return done > 0 ? "\(done)/\(total)" : "\(total)"
    }

    private var rowFillColor: Color {
        if dropHighlight != nil { return TerminalColors.amber.opacity(0.16) }
        if isDraggingCard { return BlueInsertionLine.accentBlue.opacity(0.12) }
        if isExpanded || isTopicNotesOpen { return TerminalColors.catCardHover }
        if !item.subtasks.isEmpty { return TerminalColors.catCardGlass }
        return isHovered ? TerminalColors.catCardHover : TerminalColors.catCardGlassSubtle
    }

    private var rowBorderColor: Color {
        if dropHighlight != nil { return TerminalColors.amber.opacity(0.82) }
        if isDraggingCard { return BlueInsertionLine.accentBlue.opacity(0.55) }
        if isExpanded || isTopicNotesOpen { return TerminalColors.catCardBorderFocused }
        if !item.subtasks.isEmpty { return TerminalColors.catCardBorder }
        return isHovered ? TerminalColors.catCardBorder : TerminalColors.catCardBorder.opacity(0.55)
    }

    // MARK: - Internal Task Drag Engine (Codex-Style Stationary Ghost + Blue Insertion Line)

    private func visibleSubtreeEndIndex(forVisibleIdx visIdx: Int, in visibleIds: [String], allSteps: [PersonalSubtask]) -> Int {
        guard visIdx >= 0 && visIdx < visibleIds.count,
              let fullIdx = allSteps.firstIndex(where: { $0.id == visibleIds[visIdx] }) else { return visIdx }
        let fullEnd = subtreeEndIndex(at: fullIdx, in: allSteps)
        let subtreeSet = Set(allSteps[fullIdx...fullEnd].map(\.id))
        var end = visIdx
        while end + 1 < visibleIds.count && subtreeSet.contains(visibleIds[end + 1]) {
            end += 1
        }
        return end
    }

    private func clearStepDropIndicators() {
        stepDropTarget = .none
        stepDropAnchorId = nil
        stepDropEdge = nil
        stepNestTargetId = nil
        stepIndentDeltaPreview = 0
    }

    private func handleStepDragChanged(originStepId: String, location: CGPoint, startLocation: CGPoint) {
        let steps = item.subtasks
        if draggingStepId == nil {
            guard let fullOriginIdx = steps.firstIndex(where: { $0.id == originStepId }) else { return }
            let subtreeEnd = subtreeEndIndex(at: fullOriginIdx, in: steps)
            let subtreeSet = Set(steps[fullOriginIdx...subtreeEnd].map(\.id))

            let visibleIds = visibleStepIndices(in: steps).map { steps[$0].id }
            guard let visOriginIdx = visibleIds.firstIndex(of: originStepId) else { return }
            var visSubtreeEnd = visOriginIdx
            while visSubtreeEnd + 1 < visibleIds.count && subtreeSet.contains(visibleIds[visSubtreeEnd + 1]) {
                visSubtreeEnd += 1
            }

            draggedSubtreeIds = subtreeSet
            frozenVisibleStepIds = visibleIds
            frozenVisibleStepFrames = visibleIds.map { stepFrameCache.frames[$0] ?? .zero }
            stepOriginRange = visOriginIdx...visSubtreeEnd
            clearStepDropIndicators()
            draggingStepId = originStepId
            didJustDragStep = true
            isDraggingStepExternally = false
        }

        let dx = location.x - startLocation.x
        let originStep = steps.first(where: { $0.id == originStepId })
        let originLevel = originStep?.indentLevel ?? 0

        if let cardFrame = stepFrameCache.frames["__card__"],
           onStepExternalDragChanged != nil,
           (location.y < cardFrame.minY - 14 || location.y > cardFrame.maxY + 14 || (originLevel == 0 && dx < -54)) {
            if !isDraggingStepExternally {
                isDraggingStepExternally = true
                clearStepDropIndicators()
                TaskHaptics.toggleFold()
            }
            onStepExternalDragChanged?(originStepId, location)
            return
        } else if isDraggingStepExternally {
            isDraggingStepExternally = false
            onStepExternalDragChanged?(originStepId, nil)
        }

        let rawTarget = DragReorderMath.resolveStaticDropSlot(
            cursorY: location.y,
            originRange: stepOriginRange,
            frozenFrames: frozenVisibleStepFrames,
            allowNest: true
        )

        let horizontalDelta: Int = (dx <= -20) ? -1 : (dx >= 20 ? 1 : 0)

        var nextTarget: StaticDropTarget = rawTarget
        var nextAnchorId: String? = nil
        var nextEdge: CardDropEdge? = nil
        var nextNestId: String? = nil
        var nextDropLevel: Int = originLevel
        var nextIndentDelta: Int = 0

        switch rawTarget {
        case .nestInto(let idx):
            let candidateId = frozenVisibleStepIds[idx]
            if !draggedSubtreeIds.contains(candidateId) {
                nextNestId = candidateId
            } else {
                nextTarget = .none
            }

        case .insertBefore(let idx):
            let targetId = frozenVisibleStepIds[idx]
            let targetStepLevel = steps.first(where: { $0.id == targetId })?.indentLevel ?? 0
            // Determine preceding step outside the dragged subtree to bound max allowed indent level
            var prevVisIdx = idx - 1
            while prevVisIdx >= 0 && stepOriginRange.contains(prevVisIdx) {
                prevVisIdx -= 1
            }
            let maxAllowed: Int
            if prevVisIdx < 0 {
                maxAllowed = (originLevel >= 1 && horizontalDelta >= 0) ? 1 : 0
            } else {
                let prevLevel = steps.first(where: { $0.id == frozenVisibleStepIds[prevVisIdx] })?.indentLevel ?? 0
                maxAllowed = min(prevLevel + 1, PersonalSubtask.maxIndentLevel)
            }
            let baseDesired = (horizontalDelta == 0 && targetStepLevel > originLevel)
                ? targetStepLevel
                : (originLevel + horizontalDelta)
            let resolvedLevel = min(max(0, baseDesired), maxAllowed)

            nextAnchorId = targetId
            nextEdge = .top
            nextDropLevel = resolvedLevel
            nextIndentDelta = resolvedLevel - originLevel

        case .insertAfter(let idx):
            let visEnd = visibleSubtreeEndIndex(forVisibleIdx: idx, in: frozenVisibleStepIds, allSteps: steps)
            // If target's subtree ends right above our dragged subtree, inserting after it is a no-op unless indent changes
            if visEnd + 1 == stepOriginRange.lowerBound && horizontalDelta == 0 {
                nextTarget = .none
            } else {
                let anchorId = frozenVisibleStepIds[visEnd]
                let prevLevel = steps.first(where: { $0.id == anchorId })?.indentLevel ?? 0
                let maxAllowed = min(prevLevel + 1, PersonalSubtask.maxIndentLevel)
                let resolvedLevel = min(max(0, originLevel + horizontalDelta), maxAllowed)

                nextAnchorId = anchorId
                nextEdge = .bottom
                nextDropLevel = resolvedLevel
                nextIndentDelta = resolvedLevel - originLevel
            }

        case .none:
            // Allow in-place horizontal indent/outdent without vertical reordering
            if horizontalDelta < 0 && originLevel >= 1 {
                nextIndentDelta = -1
                nextDropLevel = max(0, originLevel - 1)
            } else if horizontalDelta > 0 && stepOriginRange.lowerBound > 0 {
                let prevId = frozenVisibleStepIds[stepOriginRange.lowerBound - 1]
                let prevLevel = steps.first(where: { $0.id == prevId })?.indentLevel ?? 0
                if originLevel < min(prevLevel + 1, PersonalSubtask.maxIndentLevel) {
                    nextIndentDelta = 1
                    nextDropLevel = originLevel + 1
                }
            }
        }

        let didSlotChange = (nextTarget != stepDropTarget)
            || (nextAnchorId != stepDropAnchorId)
            || (nextEdge != stepDropEdge)
            || (nextNestId != stepNestTargetId)
            || (nextIndentDelta != stepIndentDeltaPreview)

        if didSlotChange {
            if nextTarget != .none || nextIndentDelta != 0 {
                TaskHaptics.toggleFold()
            }
            withAnimation(.easeInOut(duration: 0.10)) {
                stepDropTarget = nextTarget
                stepDropAnchorId = nextAnchorId
                stepDropEdge = nextEdge
                stepDropIndentLevel = nextDropLevel
                stepNestTargetId = nextNestId
                stepIndentDeltaPreview = nextIndentDelta
            }
        }
    }

    private func handleStepDragEnded() {
        guard let activeId = draggingStepId else { return }
        let wasExternal = isDraggingStepExternally
        let nestParentId = stepNestTargetId
        let dropTarget = stepDropTarget
        let indentDelta = stepIndentDeltaPreview
        let visibleIds = frozenVisibleStepIds

        isDraggingStepExternally = false

        if wasExternal {
            draggingStepId = nil
            draggedSubtreeIds.removeAll()
            clearStepDropIndicators()
            onStepExternalDragEnded?(activeId)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                didJustDragStep = false
            }
            return
        }

        draggingStepId = nil
        draggedSubtreeIds.removeAll()
        clearStepDropIndicators()

        if let nestParentId {
            TaskHaptics.toggleFold()
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                foldStore.setStepCollapsed(nestParentId, collapsed: false)
                todoStore.nestSubtaskUnderParent(
                    in: item,
                    draggedStepId: activeId,
                    targetParentStepId: nestParentId,
                    relation: .serial
                )
            }
        } else {
            let targetStepId: String?
            let movingDown: Bool
            switch dropTarget {
            case .insertBefore(let idx) where idx >= 0 && idx < visibleIds.count:
                targetStepId = visibleIds[idx]
                movingDown = false
            case .insertAfter(let idx) where idx >= 0 && idx < visibleIds.count:
                targetStepId = visibleIds[idx]
                movingDown = true
            default:
                targetStepId = nil
                movingDown = false
            }

            if targetStepId != nil || indentDelta != 0 {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.90)) {
                    todoStore.moveSubtaskSubtree(
                        in: item,
                        subtaskId: activeId,
                        beforeOrAfterTargetId: targetStepId,
                        moveDownPastTarget: movingDown,
                        indentDelta: indentDelta,
                        relationOverride: nil
                    )
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            didJustDragStep = false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            anchoredHeaderRow

            // 本行专属独立备注框（拖动期间保持原样不折叠，彻底避免任何组件跳动！）
            SmoothAccordion(isExpanded: isTopicNotesOpen) {
                ExpandableNoteBox(
                    placeholder: "填写本行备注（仅针对此行 · Shift+回车换行）…",
                    committedNotes: item.notes,
                    persistHeightKey: "topic:\(item.id)",
                    autoFocusToken: topicNoteAutoFocusToken,
                    onCommitChange: { updated in
                        todoStore.updateNotes(item, notes: updated)
                    },
                    onCollapse: {
                        isTopicNotesOpen = false
                    }
                )
                .padding(.leading, 14)
                .padding(.trailing, 9)
                .padding(.top, 1)
                .padding(.bottom, item.subtasks.isEmpty && !shouldShowComposerAtCardBottom ? 6 : 4)
            }

            if isExpanded, let plan = splittableMainPlan {
                splittablePlanBanner(plan)
                    .padding(.trailing, 9)
                    .transition(.opacity)
            }

            if !item.subtasks.isEmpty {
                SmoothAccordion(isExpanded: !isTreeCollapsed) {
                    linkedStepsList
                }
            }

            if shouldShowComposerAtCardBottom {
                inlineStepComposer
                    .padding(.trailing, 9)
                    .padding(.bottom, 6)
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
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    rowBorderColor,
                    style: isDraggingCard
                        ? StrokeStyle(lineWidth: 1.0, dash: [4, 3])
                        : StrokeStyle(lineWidth: dropHighlight != nil ? 1.2 : 0.8)
                )
        )
        .overlay(alignment: .top) {
            if cardDropEdge == .top {
                BlueInsertionLine(leadingInset: 8, trailingInset: 8)
                    .offset(y: -2)
            }
        }
        .overlay(alignment: .bottom) {
            if cardDropEdge == .bottom {
                BlueInsertionLine(leadingInset: 8, trailingInset: 8)
                    .offset(y: 2)
            }
        }
        .overlay(alignment: .center) {
            if let highlight = dropHighlight {
                HStack(spacing: 5) {
                    Text(highlight.bannerText)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.black)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(TerminalColors.amber.opacity(0.95))
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.35), radius: 6)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .opacity(isMainDeleteDismissing ? 0 : (isDraggingCard ? 0.34 : 1))
        .scaleEffect(isMainDeleteDismissing ? 0.97 : 1.0)
        .zIndex((cardDropEdge != nil || dropHighlight != nil) ? 90 : 0)
        .onHover { hovering in
            if hovering {
                guard !ScrollActivityTracker.shared.isScrolling else { return }
                if !isHovered { isHovered = true }
            } else if isHovered {
                isHovered = false
            }
        }
        .onChange(of: item.title) { _, newTitle in
            if isEditingTitle {
                draftTitle = newTitle
            }
        }
        .onChange(of: isExpanded) { oldVal, newVal in
            if !oldVal && newVal {
                disableChildAutoSplit = false
                if !isEditingTitle {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        if isExpanded && !isEditingTitle {
                            isNewStepFocused = true
                        }
                    }
                }
            } else if oldVal && !newVal {
                removeComposerKeyMonitor()
                flushAllDrafts()
                insertAnchor = .mainTaskAtEnd(lastInsertedMainId: nil)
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
                disableChildAutoSplit = false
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

    // MARK: - Keyboard Shortcuts Inside Inline Composer

    private func installComposerKeyMonitor() {
        removeComposerKeyMonitor()
        composerKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView else {
                return event
            }
            if tv.hasMarkedText() {
                return event
            }
            // Tab (48): 纯缩进层级调节 — Tab 向右缩进一级（下级），Shift+Tab 向左退回一级（上级）
            if event.keyCode == 48 {
                let isShift = event.modifierFlags.contains(.shift)
                DispatchQueue.main.async {
                    adjustComposerIndent(delta: isShift ? -1 : 1)
                }
                return nil
            }
            return event
        }
    }

    private func adjustComposerIndent(delta: Int) {
        let steps = item.subtasks
        if delta > 0 {
            switch insertAnchor {
            case .mainTaskAtEnd(let lastMainId):
                let prevStep: PersonalSubtask? = {
                    if let lid = lastMainId, let found = steps.first(where: { $0.id == lid }) {
                        return found
                    }
                    return steps.last(where: { $0.indentLevel == 0 }) ?? steps.last
                }()
                guard let parent = prevStep, parent.indentLevel < PersonalSubtask.maxIndentLevel else { return }
                TaskHaptics.toggleFold()
                foldStore.setStepCollapsed(parent.id, collapsed: false)
                withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                    insertAnchor = .childUnderParent(
                        parentId: parent.id,
                        lastInsertedSiblingId: nil,
                        childLevel: parent.indentLevel + 1
                    )
                }

            case .childUnderParent(let parentId, let lastSibId, let childLevel):
                let prevStep: PersonalSubtask? = {
                    if let sid = lastSibId, let found = steps.first(where: { $0.id == sid }) {
                        return found
                    }
                    if let pIdx = steps.firstIndex(where: { $0.id == parentId }) {
                        let endIdx = subtreeEndIndex(at: pIdx, in: steps)
                        if endIdx > pIdx {
                            return steps[(pIdx + 1)...endIdx].last(where: { $0.indentLevel == childLevel })
                        }
                    }
                    return nil
                }()
                guard let newParent = prevStep, newParent.indentLevel < PersonalSubtask.maxIndentLevel else { return }
                TaskHaptics.toggleFold()
                foldStore.setStepCollapsed(newParent.id, collapsed: false)
                withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                    insertAnchor = .childUnderParent(
                        parentId: newParent.id,
                        lastInsertedSiblingId: nil,
                        childLevel: newParent.indentLevel + 1
                    )
                }
            }
        } else {
            guard case .childUnderParent(let parentId, _, let childLevel) = insertAnchor else { return }
            TaskHaptics.toggleFold()
            if childLevel <= 1 {
                withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                    insertAnchor = .mainTaskAtEnd(lastInsertedMainId: parentId)
                }
            } else if let pIdx = steps.firstIndex(where: { $0.id == parentId }) {
                let targetParentLevel = childLevel - 2
                var grandParentId: String? = nil
                if pIdx > 0 {
                    for scan in stride(from: pIdx - 1, through: 0, by: -1) {
                        if steps[scan].indentLevel == targetParentLevel {
                            grandParentId = steps[scan].id
                            break
                        }
                    }
                }
                withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                    if let gpId = grandParentId {
                        insertAnchor = .childUnderParent(
                            parentId: gpId,
                            lastInsertedSiblingId: parentId,
                            childLevel: childLevel - 1
                        )
                    } else {
                        insertAnchor = .mainTaskAtEnd(lastInsertedMainId: nil)
                    }
                }
            }
        }
    }

    private func removeComposerKeyMonitor() {
        if let monitor = composerKeyMonitor {
            NSEvent.removeMonitor(monitor)
            composerKeyMonitor = nil
        }
    }

    // MARK: - State & Auto-Save

    private func flushAllDrafts() {
        if isEditingTitle && !titleCancelled {
            todoStore.updateTitle(item, title: draftTitle)
            isEditingTitle = false
        }
        let trimmedStep = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedStep.isEmpty {
            commitStepDraft(trimmedStep)
            newStepText = ""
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

    private func toggleTopicNotesFromButton() {
        TaskHaptics.toggleFold()
        if isTopicNotesOpen {
            NSApp.keyWindow?.makeFirstResponder(nil)
            isTopicNotesOpen = false
        } else {
            isTopicNotesOpen = true
            if item.notes.isEmpty {
                topicNoteAutoFocusToken &+= 1
            }
        }
    }

    private func toggleTopicSubtasksFold() {
        TaskHaptics.toggleFold()
        if !isTreeCollapsed {
            if isExpanded {
                isExpanded = false
            }
            isTreeCollapsed = true
        } else {
            isTreeCollapsed = false
        }
    }

    private func toggleSubtaskNotes(for step: PersonalSubtask) {
        TaskHaptics.toggleFold()
        if foldStore.isSubtaskNoteOpen(step.id) {
            NSApp.keyWindow?.makeFirstResponder(nil)
            foldStore.setSubtaskNoteOpen(step.id, open: false)
        } else {
            foldStore.setSubtaskNoteOpen(step.id, open: true)
            if step.notes.isEmpty {
                subtaskNoteAutoFocusTokens[step.id, default: 0] &+= 1
            }
        }
    }

    private func openMainTaskComposerAtEnd() {
        let trimmed = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            commitStepDraft(trimmed)
            newStepText = ""
        }
        isTreeCollapsed = false
        insertAnchor = .mainTaskAtEnd(lastInsertedMainId: nil)
        disableChildAutoSplit = false
        isExpanded = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if isExpanded && !isEditingTitle {
                isNewStepFocused = true
            }
        }
    }

    private func openIndentedSubtaskComposer(under parentStep: PersonalSubtask) {
        let trimmed = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            commitStepDraft(trimmed)
            newStepText = ""
        }
        isTreeCollapsed = false
        foldStore.setStepCollapsed(parentStep.id, collapsed: false)
        let targetLevel = min(parentStep.indentLevel + 1, PersonalSubtask.maxIndentLevel)
        insertAnchor = .childUnderParent(parentId: parentStep.id, lastInsertedSiblingId: nil, childLevel: targetLevel)
        disableChildAutoSplit = false
        isExpanded = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if isExpanded && !isEditingTitle {
                isNewStepFocused = true
            }
        }
    }

    private func commitStepDraft(_ raw: String) {
        switch insertAnchor {
        case .mainTaskAtEnd(let lastMainId):
            let createdId = todoStore.addMainTasksUnderTitle(
                to: item,
                titles: [raw],
                harness: newStepHarness,
                afterMainStepId: lastMainId
            )
            // 回车连加默认保持同一层级（不继续缩进 = 并行）
            if let createdId {
                insertAnchor = .mainTaskAtEnd(lastInsertedMainId: createdId)
            }

        case .childUnderParent(let parentId, let lastSibId, let childLevel):
            let parsed = TaskIntentParser.parseChildInput(raw, fallbackRelation: .serial)
            let drafts: [ParsedSubstepDraft]
            if parsed.isMultiStep && parsed.isExplicitSyntax && !disableChildAutoSplit {
                drafts = parsed.steps
            } else {
                let cleanedTitle = parsed.steps.first?.title ?? raw
                drafts = [ParsedSubstepDraft(title: cleanedTitle, relation: .serial)]
            }

            let createdId = todoStore.addIndentedChildSubtasks(
                to: item,
                parentStepId: parentId,
                afterSiblingStepId: lastSibId,
                explicitLevel: childLevel,
                drafts: drafts,
                harness: newStepHarness
            )
            // 回车连加默认保持同一缩进层级（不继续缩进 = 并行）
            if let createdId {
                insertAnchor = .childUnderParent(
                    parentId: parentId,
                    lastInsertedSiblingId: createdId,
                    childLevel: childLevel
                )
            }
        }
    }

    private func submitNewStep() {
        let trimmed = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                isExpanded = false
            }
            return
        }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
            commitStepDraft(trimmed)
        }
        newStepText = ""
        disableChildAutoSplit = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            isNewStepFocused = true
        }
    }

    // MARK: - 1. 标题（主题）Header Row（聚焦点击默认打开备注 · 只有标题完成才进「已完成」！）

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

        let isThreadFinalClear = !item.subtasks.isEmpty
        let remainingInProject = todoStore.pendingItems.filter {
            $0.projectName.caseInsensitiveCompare(item.projectName) == .orderedSame
        }.count
        let isProjectCleared = remainingInProject == 1

        let reward = TaskRewardEngine.shared.recordCompletion(
            isPromotingNext: false,
            isThreadFinalClear: isThreadFinalClear,
            isPinned: item.isPinned,
            isProjectCleared: isProjectCleared
        )
        mainRewardEvent = reward
        TaskHaptics.playReward(reward, fromHold: fromHold)

        let pendingId = todoStore.registerPendingCompletion(label: "完成标题") {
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

    @ViewBuilder
    private var headerLeadingControls: some View {
        if onCardDragChanged != nil && !item.isCompleted {
            DragGripDots(opacity: (isHovered || isDraggingCard) ? 0.55 : 0.18)
                .help("拖动排序标题；拖到其他标题上可归入成为该标题下的主任务")
                .highPriorityGesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("todoListSpace"))
                        .onChanged { value in
                            guard !isEditingTitle, !isMainCompleting, !isMainDeletingSlash, draggingStepId == nil else { return }
                            didJustDragCard = true
                            onCardDragChanged?(value.location, value.startLocation)
                        }
                        .onEnded { _ in
                            onCardDragEnded?()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                didJustDragCard = false
                            }
                        }
                )
        }

        HoldToCompleteCheckbox(
            isCompleted: item.isCompleted,
            isAnimatingComplete: isMainCompleting,
            burstProgress: mainCompleteBurst,
            celebrationColor: mainRewardEvent?.rarity.accentColor ?? TerminalColors.green,
            idleColor: item.isPinned ? TerminalColors.amber : .white.opacity(0.60),
            iconSize: 14,
            frameSize: 18,
            isPromotingNext: false,
            progress: $mainCompleteProgress,
            onShortTapWhenCompleted: { triggerMainComplete(fromHold: false) },
            onShortTapWhenActive: { flashMainHoldHint(.completeTitle) },
            onCancelCompleting: { cancelMainCompletionAnimation(cancelCelebration: true) },
            onHoldComplete: { triggerMainComplete(fromHold: false) }
        )
        .help(item.isCompleted ? "点击取消完成标题" : "点击完成整个标题并归入「已完成」")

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
    }

    @ViewBuilder
    private var headerTitleContent: some View {
        if isEditingTitle {
            TextField("修改标题…", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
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
            let fgColor: Color = {
                if isMainDeletingSlash { return Color.red.opacity(0.62) }
                if item.isCompleted || isMainCompleting { return .white.opacity(0.36) }
                return .white.opacity(0.96)
            }()

            Text(item.title)
                .font(.system(size: 13, weight: (!item.subtasks.isEmpty || item.isPinned) ? .semibold : .medium))
                .foregroundColor(fgColor)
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
                .padding(.vertical, 6.5)
                .contentShape(Rectangle())
                .overlay {
                    RowTitleInteractionOverlay(
                        isHoldEnabled: !item.isCompleted && !isMainCompleting && !isMainDeletingSlash && !isDraggingCard && draggingStepId == nil,
                        holdDuration: 2.0,
                        isPromotingNext: false,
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
                            // 有下属任务时：单点标题直接伸缩展开/收起下属任务树（与右侧 ⌄、项目分组和子任务树一致，且不干扰本行独立备注）；
                            // 无下属任务时：单点仅收起已打开的输入框；双击改名时自动无感回滚！
                            guard !isDraggingCard && !didJustDragCard && draggingStepId == nil && !isMainCompleting && !isMainDeletingSlash else { return }
                            if !item.subtasks.isEmpty {
                                let prevCollapsed = isTreeCollapsed
                                let prevExpanded = isExpanded
                                lastSingleTapAt = Date()
                                lastSingleTapRevert = {
                                    var t = Transaction()
                                    t.disablesAnimations = true
                                    withTransaction(t) {
                                        isTreeCollapsed = prevCollapsed
                                        isExpanded = prevExpanded
                                    }
                                }
                                toggleTopicSubtasksFold()
                            } else if isExpanded {
                                TaskHaptics.toggleFold()
                                let prevExpanded = isExpanded
                                lastSingleTapAt = Date()
                                lastSingleTapRevert = {
                                    var t = Transaction()
                                    t.disablesAnimations = true
                                    withTransaction(t) {
                                        isExpanded = prevExpanded
                                    }
                                }
                                isExpanded = false
                            }
                        }
                    )
                }
        }
    }

    @ViewBuilder
    private var headerTrailingControls: some View {
        HStack(spacing: 3.5) {
            // 本行专属备注预览胶囊（收起且有内容时显示）或备注开关按钮
            if !item.notes.isEmpty && !isTopicNotesOpen && !isEditingTitle && mainHoldHint == nil && !isMainCompleting {
                NoteCollapsedPreviewPill(notes: item.notes, maxChars: isHovered ? 6 : 10) {
                    TaskHaptics.toggleFold()
                    isTopicNotesOpen = true
                }
            } else if (isHovered || isTopicNotesOpen) && !isEditingTitle && !isMainCompleting && !isMainDeletingSlash && mainDeleteProgress == 0 {
                Button(action: toggleTopicNotesFromButton) {
                    Image(systemName: "note.text")
                        .font(.system(size: 10))
                        .foregroundColor(isTopicNotesOpen || !item.notes.isEmpty ? TerminalColors.amber : .white.opacity(0.46))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(isTopicNotesOpen ? "收起本行备注" : "展开/填写本行备注")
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
                    text: mainRewardEvent?.rowBadgeText ?? "✓ 标题已完成",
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
                if !item.isCompleted && mainDeleteProgress == 0 && !isMainDeletingSlash {
                    Button {
                        TaskHaptics.toggleFold()
                        openMainTaskComposerAtEnd()
                    } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "plus")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("子任务")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("在此任务下添加子任务（默认缩进；回车连加同级）")
                }

                Button(action: startInlineTitleEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.5))
                        .frame(width: 17, height: 18)
                }
                .buttonStyle(.plain)
                .opacity((mainDeleteProgress > 0 || isMainDeletingSlash) ? 0.2 : 1.0)
                .allowsHitTesting(mainDeleteProgress == 0 && !isMainDeletingSlash)
                .help("修改标题")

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
                Button(action: toggleTopicSubtasksFold) {
                    HStack(spacing: 2.5) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .bold))
                            .rotationEffect(.degrees(isTreeCollapsed ? -90 : 0))
                            .animation(.spring(response: 0.22, dampingFraction: 0.88), value: isTreeCollapsed)
                        Text(progressBadgeText)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    }
                    .foregroundColor(.white.opacity(isTreeCollapsed ? 0.78 : (isHovered ? 0.65 : 0.45)))
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .frame(minWidth: 28, minHeight: 22)
                    .background(Color.white.opacity(isTreeCollapsed ? 0.11 : (isHovered ? 0.08 : 0.05)))
                    .clipShape(Capsule())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isTreeCollapsed ? "展开下属任务" : "收起下属任务")
            } else if !isHovered && !isEditingTitle && !item.isCompleted {
                Button {
                    TaskHaptics.toggleFold()
                    openMainTaskComposerAtEnd()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.28))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("在此任务下添加子任务")
            }
        }
    }

    @ViewBuilder
    private var headerContextMenuItems: some View {
        Button("添加下属子任务（默认缩进）") { openMainTaskComposerAtEnd() }
        Button(isTopicNotesOpen ? "收起本行备注" : "展开/填写本行备注") {
            toggleTopicNotesFromButton()
        }
        if !item.subtasks.isEmpty {
            Button(isTreeCollapsed ? "展开下属任务" : "收起下属任务") {
                toggleTopicSubtasksFold()
            }
        }
        Divider()
        Button("修改标题") { startInlineTitleEdit() }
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
        Button("复制内容") { onCopy() }
        Divider()
        Button("删除标题", role: .destructive) { triggerMainDeleteSlash() }
    }

    private var anchoredHeaderRow: some View {
        HStack(alignment: .center, spacing: 5.5) {
            headerLeadingControls
            headerTitleContent
            headerTrailingControls
        }
        .padding(.leading, onCardDragChanged != nil && !item.isCompleted ? 5 : 9)
        .padding(.trailing, 8)
        .padding(.vertical, isEditingTitle ? 6.5 : 0)
        .contentShape(Rectangle())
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
        .offset(x: isMainDeleteDismissing ? 16 : mainDeleteShakeX)
        .scaleEffect(mainRowScale)
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: mainRowScale)
        .simultaneousGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .named("todoListSpace"))
                .onChanged { value in
                    guard !isEditingTitle, !isMainCompleting, !isMainDeletingSlash, draggingStepId == nil, onCardDragChanged != nil else { return }
                    didJustDragCard = true
                    onCardDragChanged?(value.location, value.startLocation)
                }
                .onEnded { _ in
                    guard onCardDragEnded != nil else { return }
                    onCardDragEnded?()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        didJustDragCard = false
                    }
                }
        )
        .contextMenu { headerContextMenuItems }
    }

    // MARK: - 2. Tasks Tree Under 标题（支持每个任务独立可伸缩备注！）

    private func splittablePlanBanner(_ plan: ParsedTaskPlan) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(TerminalColors.amber)
                .frame(width: 5, height: 5)
            Text("可拆分为标题 + \(plan.steps.count) 条子任务")
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.62))
            Spacer()
            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    isTreeCollapsed = false
                    todoStore.splitMainItem(item, using: plan)
                }
            } label: {
                Text("一键拆分")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(TerminalColors.amber)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(TerminalColors.amber.opacity(0.14))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .padding(.leading, 14)
        .padding(.top, 2)
        .padding(.bottom, 2.5)
    }

    private var linkedStepsList: some View {
        let steps = item.subtasks
        let visibleSet = Set(visibleStepIndices(in: steps).map { steps[$0].id })
        let anchorAfterId = inlineComposerAnchorStepId

        return VStack(alignment: .leading, spacing: 0) {
            Divider()
                .background(Color.white.opacity(0.055))
                .padding(.horizontal, 9)
                .padding(.bottom, 3)

            ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                let isStepVisible = visibleSet.contains(step.id)
                let subCount = childSubtreeCount(at: idx, in: steps)
                let isSubtreeCollapsed = foldStore.isStepCollapsed(step.id)
                let isDraggingThisStep = draggingStepId == step.id
                let isGhostStep = draggingStepId != nil && draggedSubtreeIds.contains(step.id)
                let isNestTarget = (stepNestTargetId == step.id)
                let dropEdgeForStep: CardDropEdge? = (stepDropAnchorId == step.id) ? stepDropEdge : nil
                let previewOutdentToLevel: Int? = (isDraggingThisStep && stepDropTarget == .none && stepIndentDeltaPreview != 0)
                    ? max(0, min(step.indentLevel + stepIndentDeltaPreview, PersonalSubtask.maxIndentLevel))
                    : nil

                Group {
                    if step.indentLevel >= 1 {
                        SmoothAccordion(isExpanded: isStepVisible) {
                            makeStepRow(
                                step: step,
                                subCount: subCount,
                                isSubtreeCollapsed: isSubtreeCollapsed,
                                isDraggingThisStep: isDraggingThisStep,
                                isGhostStep: isGhostStep,
                                isNestTarget: isNestTarget,
                                dropEdge: dropEdgeForStep,
                                dropLineIndent: leadingIndent(forLevel: stepDropIndentLevel),
                                previewLevel: previewOutdentToLevel
                            )
                        }
                    } else {
                        makeStepRow(
                            step: step,
                            subCount: subCount,
                            isSubtreeCollapsed: isSubtreeCollapsed,
                            isDraggingThisStep: isDraggingThisStep,
                            isGhostStep: isGhostStep,
                            isNestTarget: isNestTarget,
                            dropEdge: dropEdgeForStep,
                            dropLineIndent: leadingIndent(forLevel: stepDropIndentLevel),
                            previewLevel: previewOutdentToLevel
                        )
                    }
                }
                .zIndex((dropEdgeForStep != nil || isNestTarget) ? 80 : 0)

                if isExpanded && anchorAfterId == step.id {
                    inlineStepComposer
                        .padding(.bottom, 3)
                        .transition(.opacity)
                }
            }
        }
        .padding(.trailing, 8)
        .padding(.bottom, shouldShowComposerAtCardBottom ? 2 : 5)
    }

    private func makeStepRow(
        step: PersonalSubtask,
        subCount: Int,
        isSubtreeCollapsed: Bool,
        isDraggingThisStep: Bool,
        isGhostStep: Bool,
        isNestTarget: Bool,
        dropEdge: CardDropEdge?,
        dropLineIndent: CGFloat,
        previewLevel: Int?
    ) -> some View {
        let indent = leadingIndent(forLevel: step.indentLevel)
        let isTaskNotesOpen = foldStore.isSubtaskNoteOpen(step.id)

        return VStack(alignment: .leading, spacing: 0) {
            LinkedStepRow(
                step: step,
                leadingIndent: indent,
                subtreeChildCount: subCount,
                isSubtreeCollapsed: isSubtreeCollapsed,
                isTaskNotesOpen: isTaskNotesOpen,
                isDragging: isDraggingThisStep,
                isDraggingExternally: isDraggingThisStep && isDraggingStepExternally,
                externalFloatingBanner: isDraggingThisStep ? externalStepFloatingBanner : nil,
                isNestTarget: isNestTarget,
                previewTargetLevel: previewLevel,
                suppressTap: didJustDragStep || draggingStepId != nil,
                onToggleSubtreeCollapse: {
                    foldStore.toggleStep(step.id)
                },
                onToggleTaskNotes: {
                    toggleSubtaskNotes(for: step)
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
                onAddIndentedChild: {
                    TaskHaptics.toggleFold()
                    openIndentedSubtaskComposer(under: step)
                },
                onAdjustIndent: { delta in
                    TaskHaptics.toggleFold()
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                        todoStore.adjustSubtaskIndent(in: item, subtaskId: step.id, delta: delta, preferredRelation: nil)
                    }
                },
                onDetachToMain: {
                    TaskHaptics.toggleFold()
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
                        foldStore.setStepCollapsed(step.id, collapsed: false)
                        foldStore.setSubtaskNoteOpen(step.id, open: false)
                        todoStore.deleteSubtask(in: item, subtaskId: step.id)
                    }
                }
            )

            // 本行专属可伸缩备注框（拖动期间保持原样不折叠，彻底避免任何组件跳动！）
            SmoothAccordion(isExpanded: isTaskNotesOpen) {
                ExpandableNoteBox(
                    placeholder: "填写本行备注（仅针对此行 · Shift+回车换行）…",
                    committedNotes: step.notes,
                    persistHeightKey: "step:\(step.id)",
                    autoFocusToken: subtaskNoteAutoFocusTokens[step.id] ?? 0,
                    onCommitChange: { updated in
                        todoStore.updateSubtaskNotes(in: item, subtaskId: step.id, notes: updated)
                    },
                    onCollapse: {
                        foldStore.setSubtaskNoteOpen(step.id, open: false)
                    }
                )
                .padding(.leading, indent + 17)
                .padding(.trailing, 4)
                .padding(.top, 1.5)
                .padding(.bottom, 3)
            }
        }
        .opacity(isGhostStep ? 0.34 : 1.0)
        .overlay(alignment: .top) {
            if dropEdge == .top {
                BlueInsertionLine(leadingInset: dropLineIndent, trailingInset: 4)
                    .offset(y: -1.5)
            }
        }
        .overlay(alignment: .bottom) {
            if dropEdge == .bottom {
                BlueInsertionLine(leadingInset: dropLineIndent, trailingInset: 4)
                    .offset(y: 1.5)
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("todoListSpace"))
        } action: { frame in
            if draggingStepId == nil {
                stepFrameCache.frames[step.id] = frame
            }
        }
        .padding(.bottom, 2)
    }

    // MARK: - Pure Indentation Inline Composer (默认缩进 2 格；回车连加保持同级不继续缩进)

    private var inlineStepComposer: some View {
        let isIndentedSub = isComposerAddingIndentedSubtask

        return VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 5) {
                Image(systemName: "circle")
                    .font(.system(size: isIndentedSub ? 11 : 11.5))
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.leading, 2)

                TextField(
                    "添加子任务（回车连加同级 · Tab 缩进 · Shift+Tab 退回）…",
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
                    Button("继承标题") { newStepHarness = nil }
                    Divider()
                    Button("Claude") { newStepHarness = .claudeCode }
                    Button("AGY") { newStepHarness = .antigravity }
                    Button("Codex") { newStepHarness = .codex }
                } label: {
                    Text(newStepHarness?.shortBadge ?? "继承")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(newStepHarness?.accentColor ?? .white.opacity(0.42))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 2)
                        .background((newStepHarness?.accentColor ?? .white).opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                if !newStepText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        submitNewStep()
                    } label: {
                        Text("添加")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(Color.white.opacity(0.92))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        isExpanded = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.42))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help("完成收起 (Esc)")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4.5)
            .background(Color.white.opacity(0.065))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))

            if isIndentedSub && liveChildPlan.isMultiStep && liveChildPlan.isExplicitSyntax && !disableChildAutoSplit {
                HStack(spacing: 6) {
                    Text("回车将自动拆分 \(liveChildPlan.steps.count) 条子任务")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.55))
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
        .padding(.leading, leadingIndent(forLevel: composerTargetLevel))
        .padding(.vertical, 2)
    }
}

// MARK: - Task Row Under 标题（主任务 level 0 & 自动缩进串/并行小任务 level >= 1，均支持独立可伸缩备注）

struct LinkedStepRow: View {
    let step: PersonalSubtask
    let leadingIndent: CGFloat
    let subtreeChildCount: Int
    let isSubtreeCollapsed: Bool
    let isTaskNotesOpen: Bool
    let isDragging: Bool
    let isDraggingExternally: Bool
    let externalFloatingBanner: String?
    let isNestTarget: Bool
    let previewTargetLevel: Int?
    let suppressTap: Bool
    let onToggleSubtreeCollapse: () -> Void
    let onToggleTaskNotes: () -> Void
    let onStepDragChanged: (CGPoint, CGPoint) -> Void
    let onStepDragEnded: () -> Void
    let onToggleComplete: () -> Void
    let onAddIndentedChild: () -> Void
    let onAdjustIndent: (Int) -> Void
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

    // Tactile completion & deletion states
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

    private var isIndentedSubtask: Bool {
        step.indentLevel >= 1
    }

    private var stepRowScale: CGFloat {
        if isStepDeleteDismissing { return 0.95 }
        if stepCelebrationPop { return 1.018 }
        if stepCompleteProgress > 0.01 && !isStepCompleting { return 0.992 }
        if stepDeleteProgress > 0.01 && !isStepDeletingSlash { return 0.992 }
        return 1.0
    }

    private var checkboxColor: Color {
        if step.isCompleted || isStepCompleting { return TerminalColors.green }
        if !isIndentedSubtask { return .white.opacity(0.52) }
        return .white.opacity(max(0.32, 0.48 - Double(step.indentLevel) * 0.04))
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
            isPromotingNext: false,
            isThreadFinalClear: false,
            isPinned: false,
            isProjectCleared: false
        )
        stepRewardEvent = reward
        TaskHaptics.playReward(reward, fromHold: fromHold)

        let pendingId = TodoStore.shared.registerPendingCompletion(label: "完成任务") {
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

    @ViewBuilder
    private var stepLeadingControls: some View {
        DragGripDots(opacity: (isHovered || isDragging) ? 0.52 : 0.16)
            .help("拖动排序 · 拖到其他任务上自动缩进为下级子任务 · 左拉减少缩进")
            .highPriorityGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("todoListSpace"))
                    .onChanged { value in
                        guard !isEditing, !isStepCompleting, !isStepDeletingSlash else { return }
                        onStepDragChanged(value.location, value.startLocation)
                    }
                    .onEnded { _ in
                        guard !isEditing else { return }
                        onStepDragEnded()
                    }
            )

        HoldToCompleteCheckbox(
            isCompleted: step.isCompleted,
            isAnimatingComplete: isStepCompleting,
            burstProgress: stepCompleteBurst,
            celebrationColor: stepRewardEvent?.rarity.accentColor ?? TerminalColors.green,
            idleColor: checkboxColor,
            iconSize: isIndentedSubtask ? 12 : 12.8,
            frameSize: 16,
            isPromotingNext: false,
            progress: $stepCompleteProgress,
            onShortTapWhenCompleted: { triggerStepComplete(fromHold: false) },
            onShortTapWhenActive: { flashStepHoldHint(.completeTask) },
            onCancelCompleting: { cancelStepCompletionAnimation(cancelCelebration: true) },
            onHoldComplete: { triggerStepComplete(fromHold: false) }
        )
        .help(step.isCompleted ? "点击取消完成" : "点击完成此任务（仅标题完成才进入已完成）")

        if let harness = step.harness {
            Menu {
                Button("Claude") { onUpdateHarness(.claudeCode) }
                Button("AGY") { onUpdateHarness(.antigravity) }
                Button("Codex") { onUpdateHarness(.codex) }
                Divider()
                Button("继承标题") { onUpdateHarness(nil) }
            } label: {
                Text(harness.shortBadge)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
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
    }

    @ViewBuilder
    private var stepTitleContent: some View {
        if isEditing {
            TextField("修改任务（Tab 缩进为小任务 / Shift+Tab 退回上一级）…", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.system(size: isIndentedSubtask ? 11.5 : 12, weight: isIndentedSubtask ? .regular : .medium))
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
            let titleFgColor: Color = {
                if isStepDeletingSlash { return Color.red.opacity(0.62) }
                if step.isCompleted || isStepCompleting { return .white.opacity(0.32) }
                return isIndentedSubtask ? .white.opacity(0.86) : .white.opacity(0.93)
            }()

            Text(step.title)
                .font(.system(size: isIndentedSubtask ? 11.5 : 12, weight: isIndentedSubtask ? .regular : .medium))
                .foregroundColor(titleFgColor)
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
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .overlay {
                    RowTitleInteractionOverlay(
                        isHoldEnabled: !step.isCompleted && !isStepCompleting && !isStepDeletingSlash && !isDragging,
                        holdDuration: 2.0,
                        isPromotingNext: false,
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
    }

    @ViewBuilder
    private var stepTrailingControls: some View {
        HStack(spacing: 3) {
            if isDragging {
                stepDraggingBadge
            } else {
                stepIdleTrailingItems
            }
        }
    }

    @ViewBuilder
    private var stepDraggingBadge: some View {
        if let extBanner = externalFloatingBanner {
            Text(extBanner)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundColor(.black)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(TerminalColors.green)
                .clipShape(Capsule())
        } else if isDraggingExternally {
            Text("⬆ 松手独立为新标题")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundColor(.black)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(TerminalColors.green)
                .clipShape(Capsule())
        } else if let pLevel = previewTargetLevel {
            let previewLabel = pLevel == 0
                ? "⬅ 松手设为主任务"
                : (pLevel < step.indentLevel ? "⬅ 松手退回上一级" : "➡ 松手缩进为小任务")
            Text(previewLabel)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.black)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(TerminalColors.amber)
                .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private var stepIdleTrailingItems: some View {
        // 本行备注摘要胶囊（收起且有内容时常驻）或悬停备注开关按钮
        if !step.notes.isEmpty && !isTaskNotesOpen && !isEditing && stepHoldHint == nil && !isStepCompleting {
            NoteCollapsedPreviewPill(notes: step.notes, maxChars: isHovered ? 5 : 8) {
                onToggleTaskNotes()
            }
        } else if (isHovered || isTaskNotesOpen) && !isEditing && !isStepCompleting && !isStepDeletingSlash && stepDeleteProgress == 0 {
            Button(action: onToggleTaskNotes) {
                Image(systemName: "note.text")
                    .font(.system(size: 9.5))
                    .foregroundColor(isTaskNotesOpen || !step.notes.isEmpty ? TerminalColors.amber : .white.opacity(0.42))
                    .frame(width: 16, height: 17)
            }
            .buttonStyle(.plain)
            .help(isTaskNotesOpen ? "收起本行备注" : "展开/填写本行备注")
        }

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
                    .frame(width: 16, height: 17)
            }
            .buttonStyle(.plain)
            .help("设置定时提醒")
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
                text: stepRewardEvent?.rowBadgeText ?? "✓ 完成",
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
            if !step.isCompleted && stepDeleteProgress == 0 && !isStepDeletingSlash && step.indentLevel < PersonalSubtask.maxIndentLevel {
                Button(action: onAddIndentedChild) {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.84))
                        .frame(width: 18, height: 18)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("在此任务下添加下级子任务（默认缩进；回车连加同级）")
            }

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
                        .animation(.spring(response: 0.22, dampingFraction: 0.88), value: isSubtreeCollapsed)
                    if isSubtreeCollapsed {
                        Text("\(subtreeChildCount)")
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    }
                }
                .foregroundColor(.white.opacity(isSubtreeCollapsed ? 0.74 : (isHovered ? 0.62 : 0.42)))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(minWidth: 24, minHeight: 22)
                .background(Color.white.opacity(isSubtreeCollapsed ? 0.11 : (isHovered ? 0.08 : 0.03)))
                .clipShape(Capsule())
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isSubtreeCollapsed ? "展开下属 \(subtreeChildCount) 条子任务" : "收起下属子任务")
        }
    }

    @ViewBuilder
    private var stepIndentGuidesBackground: some View {
        if step.indentLevel >= 1 {
            ZStack(alignment: .leading) {
                ForEach(0 ..< min(step.indentLevel, PersonalSubtask.maxIndentLevel), id: \.self) { col in
                    Rectangle()
                        .fill(Color.white.opacity(col + 1 == step.indentLevel ? 0.16 : 0.08))
                        .frame(width: 1.2)
                        .padding(.leading, 21 + CGFloat(col) * 20)
                }
            }
        }
    }

    @ViewBuilder
    private var stepNestSplitOverlay: some View {
        if isNestTarget {
            HStack(spacing: 4) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9.5, weight: .bold))
                Text("松手缩进为下级子任务")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(TerminalColors.amber.opacity(0.92))
            )
            .padding(.leading, max(6, leadingIndent - 6))
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var stepContextMenuItems: some View {
        Button(isTaskNotesOpen ? "收起本行备注" : "展开/填写本行备注") {
            onToggleTaskNotes()
        }
        Divider()
        if step.indentLevel < PersonalSubtask.maxIndentLevel {
            Button("添加下级子任务（默认缩进）") { onAddIndentedChild() }
            Button("向右缩进一级 (Tab)") { onAdjustIndent(1) }
        }
        if isIndentedSubtask {
            Button(step.indentLevel == 1 ? "取消缩进（回到主层级）" : "向左减少一级缩进 (Shift+Tab)") {
                onAdjustIndent(-1)
            }
        }
        Button("独立为顶层标题卡片") { onDetachToMain() }
        if subtreeChildCount > 0 {
            Button(isSubtreeCollapsed ? "展开下属子任务" : "收起下属子任务") { onToggleSubtreeCollapse() }
        }
        Menu("指定工具") {
            Button("Claude") { onUpdateHarness(.claudeCode) }
            Button("AGY") { onUpdateHarness(.antigravity) }
            Button("Codex") { onUpdateHarness(.codex) }
            Divider()
            Button("继承标题") { onUpdateHarness(nil) }
        }
        Button("修改文字") { startStepInlineEdit() }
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

    private var stepStrokeColor: Color {
        if isNestTarget {
            return TerminalColors.amber
        }
        return isDragging ? BlueInsertionLine.accentBlue.opacity(0.45) : Color.clear
    }

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            stepLeadingControls
            stepTitleContent
            stepTrailingControls
        }
        .padding(.leading, leadingIndent)
        .padding(.trailing, 4)
        .padding(.vertical, isEditing ? 3.5 : 0)
        .contentShape(Rectangle())
        .background(alignment: .leading) { stepIndentGuidesBackground }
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
                .fill(isDragging ? BlueInsertionLine.accentBlue.opacity(0.06) : (isHovered ? Color.white.opacity(0.05) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    stepStrokeColor,
                    style: isDragging
                        ? StrokeStyle(lineWidth: 0.9, dash: [3.5, 2.5])
                        : StrokeStyle(lineWidth: isNestTarget ? 1.1 : 0.8)
                )
        )
        .overlay { stepNestSplitOverlay }
        .opacity(isStepDeleteDismissing ? 0 : 1)
        .offset(x: isStepDeleteDismissing ? 16 : stepDeleteShakeX)
        .scaleEffect(stepRowScale)
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: stepRowScale)
        .simultaneousGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .named("todoListSpace"))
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
        .contextMenu { stepContextMenuItems }
    }

    private func installEditKeyMonitor() {
        removeEditKeyMonitor()
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView else {
                return event
            }
            if tv.hasMarkedText() {
                return event
            }
            if event.keyCode == 48 {
                let isShift = event.modifierFlags.contains(.shift)
                DispatchQueue.main.async {
                    onAdjustIndent(isShift ? -1 : 1)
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
