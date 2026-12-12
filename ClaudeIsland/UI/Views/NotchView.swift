//
//  NotchView.swift
//  ClaudeIsland
//
//  The main dynamic island SwiftUI view with accurate notch shape
//

import AppKit
import CoreGraphics
import SwiftUI

// Corner radius constants
private let cornerRadiusInsets = (
    opened: (top: CGFloat(19), bottom: CGFloat(24)),
    closed: (top: CGFloat(6), bottom: CGFloat(14))
)

struct NotchView: View {
    @ObservedObject var viewModel: NotchViewModel
    @StateObject private var sessionMonitor = ClaudeSessionMonitor()
    @ObservedObject private var updateManager = UpdateManager.shared
    @ObservedObject private var todoStore = TodoStore.shared
    @ObservedObject private var floatingWindow = FloatingTodoWindowController.shared
    @State private var isVisible: Bool = false
    @State private var isHovering: Bool = false
    @State private var hideWork: DispatchWorkItem?

    // MARK: - Sizing

    private var closedNotchSize: CGSize {
        CGSize(
            width: viewModel.deviceNotchRect.width,
            height: viewModel.deviceNotchRect.height
        )
    }

    private var notchSize: CGSize {
        switch viewModel.status {
        case .closed, .popping:
            return closedNotchSize
        case .opened:
            return viewModel.openedSize
        }
    }

    // MARK: - Corner Radii

    private var topCornerRadius: CGFloat {
        viewModel.status == .opened
            ? cornerRadiusInsets.opened.top
            : cornerRadiusInsets.closed.top
    }

    private var bottomCornerRadius: CGFloat {
        viewModel.status == .opened
            ? cornerRadiusInsets.opened.bottom
            : cornerRadiusInsets.closed.bottom
    }

    private var currentNotchShape: NotchShape {
        NotchShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
    }

    // Snappy, fluid open/close springs
    private let openAnimation = Animation.spring(response: 0.34, dampingFraction: 0.86, blendDuration: 0)
    private let closeAnimation = Animation.spring(response: 0.28, dampingFraction: 0.96, blendDuration: 0)

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .top) {
            // Outer container does NOT receive hits - only the notch content does
            VStack(spacing: 0) {
                notchLayout
                    .frame(
                        maxWidth: viewModel.status == .opened ? notchSize.width : nil,
                        alignment: .top
                    )
                    .clipped()
                    .padding(
                        .horizontal,
                        viewModel.status == .opened
                            ? cornerRadiusInsets.opened.top
                            : cornerRadiusInsets.closed.bottom
                    )
                    .padding([.horizontal, .bottom], viewModel.status == .opened ? 12 : 0)
                    .background {
                        currentNotchShape
                            .fill(.black)
                            .overlay(alignment: .top) {
                                Rectangle()
                                    .fill(.black)
                                    .frame(height: 1)
                                    .padding(.horizontal, topCornerRadius)
                            }
                            .shadow(
                                color: (viewModel.status == .opened || isHovering) ? .black.opacity(0.7) : .clear,
                                radius: 6
                            )
                    }
                    .frame(
                        maxWidth: viewModel.status == .opened ? notchSize.width : nil,
                        maxHeight: viewModel.status == .opened ? notchSize.height : nil,
                        alignment: .top
                    )
                    .animation(viewModel.status == .opened ? openAnimation : closeAnimation, value: viewModel.status)
                    .animation(openAnimation, value: notchSize) // Animate container size changes between content types
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                            isHovering = hovering
                        }
                    }
                    .onTapGesture {
                        if viewModel.status != .opened {
                            viewModel.notchOpen(reason: .click)
                        }
                    }
            }
        }
        .opacity(isVisible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .onAppear {
            sessionMonitor.startMonitoring()
            // On non-notched devices (or if already opened before appear), ensure view is visible
            if !viewModel.hasPhysicalNotch || viewModel.status != .closed {
                isVisible = true
            }
            syncPowerState()
        }
        .onChange(of: viewModel.status) { oldStatus, newStatus in
            handleStatusChange(from: oldStatus, to: newStatus)
            syncPowerState()
        }
        .onChange(of: viewModel.contentType) { _, _ in
            syncPowerState()
        }
    }

    // MARK: - Notch Layout

    @ViewBuilder
    private var notchLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row: completely empty & invisible when closed; clean header when opened
            headerRow
                .frame(height: max(24, closedNotchSize.height))

            // Main content only when opened
            if viewModel.status == .opened {
                contentView
                    .frame(width: notchSize.width - 24) // Fixed width to prevent reflow
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.88, anchor: .top)
                                .combined(with: .opacity)
                                .animation(.spring(response: 0.32, dampingFraction: 0.86)),
                            removal: .opacity.animation(.easeOut(duration: 0.14))
                        )
                    )
            }
        }
    }

    // MARK: - Header Row (100% Quiet When Closed -> Clean Header When Opened)

    @ViewBuilder
    private var headerRow: some View {
        HStack(spacing: 0) {
            if viewModel.status == .opened {
                openedHeaderContent
            } else {
                // Closed: completely quiet, blended into physical notch — expands only on user click/hover
                Rectangle()
                    .fill(.clear)
                    .frame(width: closedNotchSize.width - 20)
            }
        }
        .frame(height: closedNotchSize.height)
    }

    // MARK: - Opened Header Content

    @ViewBuilder
    private var openedHeaderContent: some View {
        HStack(spacing: 8) {
            // Calm static mascot icon
            ClaudeCrabIcon(size: 14, animateLegs: false)
                .padding(.leading, 8)

            // Segmented Switcher: 我的待办 (Primary Default) vs AI 状态
            HStack(spacing: 4) {
                headerTabPill(
                    title: "我的待办",
                    badgeText: todoStore.pendingCount > 0 ? "\(todoStore.pendingCount)" : nil,
                    badgeColor: TerminalColors.amber,
                    isActive: viewModel.contentType == .todos
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        viewModel.showTodos()
                    }
                }

                headerTabPill(
                    title: "AI 状态",
                    badgeText: nil,
                    badgeColor: .white.opacity(0.45),
                    isActive: viewModel.contentType == .instances
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        viewModel.showInstances()
                    }
                }
            }
            .padding(.leading, 4)

            Spacer()

            // Detachable Desktop Floating Window toggle
            Button {
                TaskHaptics.toggleFold()
                if floatingWindow.isVisible {
                    floatingWindow.hide()
                } else {
                    viewModel.notchClose()
                    floatingWindow.show(activate: true)
                }
            } label: {
                Image(systemName: floatingWindow.isVisible ? "macwindow.on.rectangle" : "macwindow")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(floatingWindow.isVisible ? TerminalColors.amber : .white.opacity(0.42))
                    .frame(width: 22, height: 22)
                    .background(floatingWindow.isVisible ? TerminalColors.amber.opacity(0.14) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(floatingWindow.isVisible ? "关闭桌面浮窗 (⌥⇧F)" : "弹出桌面浮窗 (⌥⇧F)")

            // Collapse notch button
            Button {
                viewModel.notchClose()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white.opacity(0.35))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("收起灵动岛 (⌥⇧N)")

            // Menu toggle
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    viewModel.toggleMenu()
                    if viewModel.contentType == .menu {
                        updateManager.markUpdateSeen()
                    }
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: viewModel.contentType == .menu ? "xmark" : "line.3.horizontal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())

                    if updateManager.hasUnseenUpdate && viewModel.contentType != .menu {
                        Circle()
                            .fill(TerminalColors.green)
                            .frame(width: 6, height: 6)
                            .offset(x: -2, y: 2)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func headerTabPill(
        title: String,
        badgeText: String?,
        badgeColor: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(isActive ? .black.opacity(0.72) : badgeColor)
                }
            }
            .foregroundColor(isActive ? .black : .white.opacity(0.62))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(isActive ? Color.white.opacity(0.92) : Color.white.opacity(0.08))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content View (Opened State)

    @ViewBuilder
    private var contentView: some View {
        Group {
            switch viewModel.contentType {
            case .instances:
                ClaudeInstancesView(
                    sessionMonitor: sessionMonitor,
                    viewModel: viewModel
                )
            case .todos:
                TodosView(
                    todoStore: todoStore
                )
            case .menu:
                NotchMenuView(viewModel: viewModel)
            case .chat(let session):
                ChatView(
                    sessionId: session.sessionId,
                    initialSession: session,
                    sessionMonitor: sessionMonitor,
                    viewModel: viewModel
                )
                .id(session.sessionId)
            }
        }
        .frame(width: notchSize.width - 24) // Fixed width to prevent text reflow
    }

    // MARK: - Event Handlers

    private func syncPowerState() {
        let isOpened = (viewModel.status == .opened)
        let showingAI: Bool
        switch viewModel.contentType {
        case .instances, .chat:
            showingAI = true
        case .todos, .menu:
            showingAI = false
        }
        PowerSleepManager.shared.updateNotchState(opened: isOpened, showingAI: showingAI)
    }

    private func handleStatusChange(from oldStatus: NotchStatus, to newStatus: NotchStatus) {
        hideWork?.cancel()
        hideWork = nil
        switch newStatus {
        case .opened, .popping:
            isVisible = true
        case .closed:
            guard viewModel.hasPhysicalNotch else { return }
            let work = DispatchWorkItem {
                if viewModel.status == .closed {
                    isVisible = false
                }
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
        }
    }
}
