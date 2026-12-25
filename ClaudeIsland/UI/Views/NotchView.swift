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
    @ObservedObject private var updateManager = UpdateManager.shared
    @ObservedObject private var todoStore = TodoStore.shared
    @ObservedObject private var diaryStore = DiaryStore.shared
    @ObservedObject private var floatingWindow = FloatingTodoWindowController.shared
    @ObservedObject private var wallpaperManager = ThemeWallpaperManager.shared
    @State private var isVisible: Bool = false
    @State private var isHovering: Bool = false
    @State private var showQuickWallpaperDrawer: Bool = false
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
                        ZStack {
                            if viewModel.status == .opened {
                                ThemeWallpaperBackdrop(manager: wallpaperManager)
                                    .clipShape(currentNotchShape)
                                    .overlay {
                                        currentNotchShape
                                            .stroke(TerminalColors.catLavender.opacity(0.24), lineWidth: 0.8)
                                    }
                            } else {
                                currentNotchShape
                                    .fill(.black)
                            }
                        }
                        .overlay(alignment: .top) {
                            Rectangle()
                                .fill(viewModel.status == .opened ? TerminalColors.catMidnightDeep : .black)
                                .frame(height: 1)
                                .padding(.horizontal, topCornerRadius)
                        }
                        .shadow(
                            color: (viewModel.status == .opened || isHovering) ? .black.opacity(0.75) : .clear,
                            radius: 8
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
                VStack(spacing: 0) {
                    if showQuickWallpaperDrawer && viewModel.contentType != .menu {
                        WallpaperSwitcherPanel(manager: wallpaperManager)
                            .padding(.horizontal, 10)
                            .padding(.top, 4)
                            .padding(.bottom, 6)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    contentView
                }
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
        HStack(spacing: 7) {
            // Adorable heterochromia Star-Cat mascot emblem
            StarCatIcon(size: 16)
                .padding(.leading, 8)

            // Segmented Switcher: 我的待办 / 日记
            HStack(spacing: 4) {
                headerTabPill(
                    icon: "pawprint.fill",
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
                    icon: "sparkles",
                    title: "日记",
                    badgeText: diaryStore.hasEntryForToday ? "✓" : nil,
                    badgeColor: TerminalColors.green,
                    isActive: viewModel.contentType == .diary
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        viewModel.showDiary()
                    }
                }
            }
            .padding(.leading, 3)

            Spacer()

            // Quick Cat Wallpaper Switcher toggle
            if viewModel.contentType != .menu {
                Button {
                    TaskHaptics.toggleFold()
                    wallpaperManager.reloadCustomWallpapers()
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        showQuickWallpaperDrawer.toggle()
                    }
                } label: {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(showQuickWallpaperDrawer ? TerminalColors.catLavender : .white.opacity(0.55))
                        .frame(width: 22, height: 22)
                        .background(showQuickWallpaperDrawer ? TerminalColors.catLavender.opacity(0.18) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("快速切换猫猫背景 / 调整文字遮罩")
            }

            // Detachable Desktop Floating Window toggle
            Button {
                TaskHaptics.toggleFold()
                if floatingWindow.isVisible {
                    floatingWindow.hide()
                } else {
                    let targetTab: FloatingWindowTab = (viewModel.contentType == .diary) ? .diary : .todos
                    showQuickWallpaperDrawer = false
                    viewModel.notchClose()
                    floatingWindow.show(activate: true, tab: targetTab)
                }
            } label: {
                Image(systemName: floatingWindow.isVisible ? "macwindow.on.rectangle" : "macwindow")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(floatingWindow.isVisible ? TerminalColors.catLavender : .white.opacity(0.50))
                    .frame(width: 22, height: 22)
                    .background(floatingWindow.isVisible ? TerminalColors.catLavender.opacity(0.16) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(floatingWindow.isVisible ? "关闭桌面浮窗 (⌥⇧F)" : "弹出桌面浮窗 (⌥⇧F)")

            // Collapse notch button
            Button {
                showQuickWallpaperDrawer = false
                viewModel.notchClose()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white.opacity(0.42))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("收起灵动岛 (⌥⇧N)")

            // Menu toggle
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    showQuickWallpaperDrawer = false
                    viewModel.toggleMenu()
                    if viewModel.contentType == .menu {
                        updateManager.markUpdateSeen()
                    }
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: viewModel.contentType == .menu ? "xmark" : "line.3.horizontal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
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
        icon: String,
        title: String,
        badgeText: String?,
        badgeColor: Color,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(isActive ? TerminalColors.catMidnightDeep.opacity(0.82) : TerminalColors.catLavender.opacity(0.85))
                Text(title)
                    .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(isActive ? TerminalColors.catMidnightDeep.opacity(0.75) : badgeColor)
                }
            }
            .foregroundColor(isActive ? TerminalColors.catMidnightDeep : TerminalColors.catStarlight.opacity(0.78))
            .padding(.horizontal, 8.5)
            .padding(.vertical, 3.5)
            .background(
                isActive
                    ? Color(red: 0.92, green: 0.90, blue: 1.0)
                    : TerminalColors.catCardGlassSubtle
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActive ? TerminalColors.catLavender.opacity(0.5) : TerminalColors.catCardBorder,
                        lineWidth: 0.65
                    )
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content View (Opened State)

    @ViewBuilder
    private var contentView: some View {
        Group {
            switch viewModel.contentType {
            case .todos:
                TodosView(
                    todoStore: todoStore
                )
            case .diary:
                DiaryView(
                    diaryStore: diaryStore
                )
            case .menu:
                NotchMenuView(viewModel: viewModel)
            }
        }
        .frame(width: notchSize.width - 24) // Fixed width to prevent text reflow
    }

    // MARK: - Event Handlers

    private func syncPowerState() {
        let isOpened = (viewModel.status == .opened)
        PowerSleepManager.shared.updateNotchState(opened: isOpened)
    }

    private func handleStatusChange(from oldStatus: NotchStatus, to newStatus: NotchStatus) {
        hideWork?.cancel()
        hideWork = nil
        switch newStatus {
        case .opened, .popping:
            isVisible = true
        case .closed:
            showQuickWallpaperDrawer = false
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
