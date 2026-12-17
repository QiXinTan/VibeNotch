//
//  ClaudeInstancesView.swift
//  VibeNotchMulti (Fork of farouqaldori/vibe-notch)
//
//  Unified multi-harness sessions list (Antigravity + Codex + Claude Code) matching Dynamic Island aesthetic
//

import Combine
import SwiftUI

struct ClaudeInstancesView: View {
    @ObservedObject var sessionMonitor: ClaudeSessionMonitor
    @ObservedObject var viewModel: NotchViewModel
    @ObservedObject private var foldStore = TodoFoldStateStore.shared

    private var selectedHarness: AgentHarness? {
        foldStore.preferredInstancesHarnessFilter
    }

    var body: some View {
        VStack(spacing: 0) {
            harnessFilterBar
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 6)

            Divider()
                .background(Color.white.opacity(0.08))

            if sortedInstances.isEmpty {
                emptyState
            } else {
                instancesList
            }
        }
    }

    // MARK: - Harness Filter Bar

    private var harnessFilterBar: some View {
        HStack(spacing: 5) {
            filterChip(
                label: "全部",
                color: .white,
                count: sessionMonitor.instances.count,
                isSelected: selectedHarness == nil
            ) {
                foldStore.preferredInstancesHarnessFilter = nil
            }

            ForEach(AgentHarness.allCases) { harness in
                let count = sessionMonitor.instances.filter { $0.harness == harness }.count
                filterChip(
                    label: harness.shortBadge,
                    color: harness.accentColor,
                    count: count,
                    isSelected: selectedHarness == harness
                ) {
                    foldStore.preferredInstancesHarnessFilter = (selectedHarness == harness) ? nil : harness
                }
            }

            Spacer()

            let workingCount = sessionMonitor.instances.filter { $0.phase.isActive }.count
            let attentionCount = sessionMonitor.pendingApprovalCount
            let unreadCount = sessionMonitor.unreadFinishedCount

            if unreadCount > 0 {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) {
                        sessionMonitor.markAllAsRead()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10))
                        Text("\(unreadCount) 新完结 · 全部已读")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundColor(TerminalColors.green)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(TerminalColors.green.opacity(0.14))
                    .overlay(
                        Capsule().strokeBorder(TerminalColors.green.opacity(0.35), lineWidth: 0.7)
                    )
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("将所有已完结对话标记为已读")
            } else if attentionCount > 0 {
                Text("🔔 \(attentionCount) 待确认")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(TerminalColors.amber)
            } else if workingCount > 0 {
                Text("\(workingCount) 运行中")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.45))
            }
        }
    }

    private func filterChip(label: String, color: Color, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if label != "全部" {
                    Circle()
                        .fill(color)
                        .frame(width: 5, height: 5)
                }
                Text(label)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(isSelected ? .black.opacity(0.65) : .white.opacity(0.38))
            }
            .foregroundColor(isSelected ? .black : .white.opacity(0.7))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(isSelected ? Color.white.opacity(0.92) : Color.white.opacity(0.08))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text(selectedHarness == nil ? "暂无活跃 AI 会话" : "暂无 \(selectedHarness!.displayName) 会话")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.45))

            Text("正在自动监听 Antigravity (agy) · Codex · Claude Code")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.28))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Instances List

    /// Priority: waitingForApproval > unreadFinished > processing/compacting > waitingForInput > idle
    private var sortedInstances: [SessionState] {
        sessionMonitor.instances
            .filter { selectedHarness == nil || $0.harness == selectedHarness }
            .sorted { a, b in
                let priorityA = sessionPriority(a)
                let priorityB = sessionPriority(b)
                if priorityA != priorityB {
                    return priorityA < priorityB
                }
                return a.lastActivity > b.lastActivity
            }
    }

    private func sessionPriority(_ session: SessionState) -> Int {
        if session.phase.isWaitingForApproval { return 0 }
        if sessionMonitor.isUnreadFinished(session.sessionId) { return 1 }
        switch session.phase {
        case .processing, .compacting: return 2
        case .waitingForInput: return 3
        case .idle, .ended: return 4
        case .waitingForApproval: return 0
        }
    }

    private var instancesList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 2) {
                ForEach(sortedInstances) { session in
                    let isUnread = sessionMonitor.isUnreadFinished(session.sessionId)
                    InstanceRow(
                        session: session,
                        isUnreadFinished: isUnread,
                        onMarkRead: { sessionMonitor.markAsRead(sessionId: session.sessionId) },
                        onFocus: {
                            sessionMonitor.markAsRead(sessionId: session.sessionId)
                            focusSession(session)
                        },
                        onChat: {
                            sessionMonitor.markAsRead(sessionId: session.sessionId)
                            openChat(session)
                        },
                        onArchive: { archiveSession(session) },
                        onApprove: { approveSession(session) },
                        onReject: { rejectSession(session) },
                        onPromoteTodo: {
                            sessionMonitor.markAsRead(sessionId: session.sessionId)
                            promoteToTodo(session)
                        }
                    )
                    .id(session.stableId)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Actions

    private func focusSession(_ session: SessionState) {
        if session.harness == .claudeCode && session.isInTmux {
            Task {
                let hasYabai = await WindowFinder.shared.isYabaiAvailable()
                if hasYabai {
                    if let pid = session.pid {
                        _ = await YabaiController.shared.focusWindow(forClaudePid: pid)
                    } else {
                        _ = await YabaiController.shared.focusWindow(forWorkingDirectory: session.cwd)
                    }
                    return
                }
                await MainActor.run {
                    MultiHarnessMonitor.shared.focusApp(for: session)
                }
            }
        } else {
            MultiHarnessMonitor.shared.focusApp(for: session)
        }
    }

    private func openChat(_ session: SessionState) {
        viewModel.showChat(for: session)
    }

    private func approveSession(_ session: SessionState) {
        sessionMonitor.approvePermission(sessionId: session.sessionId)
    }

    private func rejectSession(_ session: SessionState) {
        sessionMonitor.denyPermission(sessionId: session.sessionId, reason: nil)
    }

    private func archiveSession(_ session: SessionState) {
        sessionMonitor.archiveSession(sessionId: session.sessionId)
    }

    private func promoteToTodo(_ session: SessionState) {
        TodoStore.shared.promoteFromSession(session)
    }
}

// MARK: - Instance Row

struct InstanceRow: View {
    let session: SessionState
    let isUnreadFinished: Bool
    let onMarkRead: () -> Void
    let onFocus: () -> Void
    let onChat: () -> Void
    let onArchive: () -> Void
    let onApprove: () -> Void
    let onReject: () -> Void
    let onPromoteTodo: () -> Void

    @State private var isHovered = false
    @State private var spinnerPhase = 0
    @State private var promotedFlash = false

    private let spinnerSymbols = ["·", "✢", "✳", "∗", "✻", "✽"]
    private let spinnerTimer = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()

    private var isWaitingForApproval: Bool {
        session.phase.isWaitingForApproval
    }

    /// Only live Claude Code hook sessions support inline Allow/Deny over Unix socket
    private var canInlineApprove: Bool {
        isWaitingForApproval && session.harness == .claudeCode && session.pendingToolName != "AskUserQuestion"
    }

    private var phaseStatusText: String {
        switch session.phase {
        case .processing: return "正在处理中..."
        case .compacting: return "正在压缩上下文..."
        case .waitingForInput: return "已完成 · 等待你的指示"
        case .waitingForApproval: return "等待你确认"
        case .idle: return "空闲"
        case .ended: return "已结束"
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            stateIndicator
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    // Harness Badge (AGY / Codex / CC)
                    Text(session.harness.shortBadge)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(session.harness.accentColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(session.harness.accentColor.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 4))

                    // Project Name Pill
                    if !session.projectName.isEmpty && session.projectName != session.displayTitle {
                        Text(session.projectName)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.75))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.09))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .lineLimit(1)
                    }

                    Text(session.displayTitle)
                        .font(.system(size: 12.5, weight: isUnreadFinished ? .semibold : .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    if isUnreadFinished {
                        Text("新完结")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(TerminalColors.green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(TerminalColors.green.opacity(0.16))
                            .clipShape(Capsule())
                    }

                    if session.usage.totalTokens > 0 {
                        Text(session.usage.formattedTotal)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.3))
                    }
                }

                // Subtitle: what AI is currently doing or waiting for
                subtitleView
            }

            Spacer(minLength: 4)

            // Right-side actions
            if canInlineApprove {
                InlineApprovalButtons(
                    onChat: onChat,
                    onApprove: onApprove,
                    onReject: onReject
                )
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            } else {
                HStack(spacing: 4) {
                    // 1-click promote to personal My Todos
                    IconButton(
                        icon: promotedFlash ? "checkmark" : "checklist",
                        tint: promotedFlash ? TerminalColors.green : nil
                    ) {
                        onPromoteTodo()
                        promotedFlash = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            promotedFlash = false
                        }
                    }
                    .help("转入「我的待办」")

                    // View live transcript
                    IconButton(icon: "bubble.left") {
                        onChat()
                    }
                    .help("查看对话记录")

                    // Jump straight to Antigravity / Terminal
                    IconButton(icon: "arrow.up.forward.app") {
                        onFocus()
                    }
                    .help("切换到 \(session.harness.displayName)")

                    // Archive idle/completed session
                    if session.phase == .idle || session.phase == .waitingForInput {
                        IconButton(icon: "archivebox") {
                            onArchive()
                        }
                        .help("归档此会话")
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onChat()
        }
        .onTapGesture {
            if isUnreadFinished {
                onMarkRead()
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isWaitingForApproval)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(
                    isHovered
                        ? Color.white.opacity(0.07)
                        : (isWaitingForApproval
                            ? TerminalColors.amber.opacity(0.07)
                            : (isUnreadFinished ? TerminalColors.green.opacity(0.075) : Color.clear))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(
                    isUnreadFinished && !isWaitingForApproval ? TerminalColors.green.opacity(0.28) : Color.clear,
                    lineWidth: 0.75
                )
        )
        .onHover { isHovered = $0 }
    }

    @ViewBuilder
    private var subtitleView: some View {
        if isWaitingForApproval, let toolName = session.pendingToolName {
            HStack(spacing: 4) {
                Text(MCPToolFormatter.formatToolName(toolName))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(TerminalColors.amber.opacity(0.95))
                if let input = session.pendingToolInput ?? session.lastMessage {
                    Text(input)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
        } else if let role = session.lastMessageRole {
            switch role {
            case "tool":
                HStack(spacing: 4) {
                    if let toolName = session.lastToolName {
                        Text(MCPToolFormatter.formatToolName(toolName))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(session.harness.accentColor.opacity(0.85))
                    }
                    if let input = session.lastMessage {
                        Text(input)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
            case "user":
                HStack(spacing: 4) {
                    Text("You:")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    if let msg = session.lastMessage {
                        Text(msg)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.42))
                            .lineLimit(1)
                    }
                }
            default:
                if let msg = session.lastMessage {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                }
            }
        } else if let lastMsg = session.lastMessage {
            Text(lastMsg)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.45))
                .lineLimit(1)
        } else {
            Text(phaseStatusText)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.4))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var stateIndicator: some View {
        switch session.phase {
        case .processing, .compacting:
            Text(spinnerSymbols[spinnerPhase % spinnerSymbols.count])
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(session.harness.accentColor)
                .onReceive(spinnerTimer) { _ in
                    spinnerPhase = (spinnerPhase + 1) % spinnerSymbols.count
                }
        case .waitingForApproval:
            Text(spinnerSymbols[spinnerPhase % spinnerSymbols.count])
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(TerminalColors.amber)
                .onReceive(spinnerTimer) { _ in
                    spinnerPhase = (spinnerPhase + 1) % spinnerSymbols.count
                }
        case .waitingForInput:
            Circle()
                .fill(TerminalColors.green)
                .frame(width: 6, height: 6)
        case .idle, .ended:
            Circle()
                .fill(Color.white.opacity(0.22))
                .frame(width: 6, height: 6)
        }
    }
}

// MARK: - Inline Approval Buttons

struct InlineApprovalButtons: View {
    let onChat: () -> Void
    let onApprove: () -> Void
    let onReject: () -> Void

    @State private var showChatButton = false
    @State private var showDenyButton = false
    @State private var showAllowButton = false

    var body: some View {
        HStack(spacing: 6) {
            IconButton(icon: "bubble.left") {
                onChat()
            }
            .opacity(showChatButton ? 1 : 0)
            .scaleEffect(showChatButton ? 1 : 0.8)

            Button {
                onReject()
            } label: {
                Text("Deny")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.1))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .opacity(showDenyButton ? 1 : 0)
            .scaleEffect(showDenyButton ? 1 : 0.8)

            Button {
                onApprove()
            } label: {
                Text("Allow")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.9))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .opacity(showAllowButton ? 1 : 0)
            .scaleEffect(showAllowButton ? 1 : 0.8)
        }
        .onAppear {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7).delay(0.0)) {
                showChatButton = true
            }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7).delay(0.05)) {
                showDenyButton = true
            }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7).delay(0.1)) {
                showAllowButton = true
            }
        }
    }
}

// MARK: - Icon Button

struct IconButton: View {
    let icon: String
    var tint: Color? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(tint ?? (isHovered ? .white.opacity(0.85) : .white.opacity(0.42)))
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isHovered ? Color.white.opacity(0.1) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Compact Terminal Button

struct CompactTerminalButton: View {
    let isEnabled: Bool
    let onTap: () -> Void

    var body: some View {
        Button {
            if isEnabled {
                onTap()
            }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "terminal")
                    .font(.system(size: 8, weight: .medium))
                Text("Go to Terminal")
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundColor(isEnabled ? .white.opacity(0.9) : .white.opacity(0.3))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(isEnabled ? Color.white.opacity(0.15) : Color.white.opacity(0.05))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Terminal Button

struct TerminalButton: View {
    let isEnabled: Bool
    let onTap: () -> Void

    var body: some View {
        Button {
            if isEnabled {
                onTap()
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "terminal")
                    .font(.system(size: 9, weight: .medium))
                Text("Terminal")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundColor(isEnabled ? .black : .white.opacity(0.4))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isEnabled ? Color.white.opacity(0.95) : Color.white.opacity(0.1))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
