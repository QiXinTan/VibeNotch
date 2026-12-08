//
//  NotchViewModel.swift
//  ClaudeIsland
//
//  State management for the dynamic island
//

import AppKit
import Combine
import SwiftUI

enum NotchStatus: Equatable {
    case closed
    case opened
    case popping
}

enum NotchOpenReason {
    case click
    case hover
    case notification
    case boot
    case unknown
}

enum NotchContentType: Equatable {
    case instances
    case todos
    case menu
    case chat(SessionState)

    var id: String {
        switch self {
        case .instances: return "instances"
        case .todos: return "todos"
        case .menu: return "menu"
        case .chat(let session): return "chat-\(session.sessionId)"
        }
    }
}

@MainActor
class NotchViewModel: ObservableObject {
    // MARK: - Published State

    @Published var status: NotchStatus = .closed
    @Published var openReason: NotchOpenReason = .unknown
    @Published var contentType: NotchContentType = .todos
    @Published var isHovering: Bool = false

    // MARK: - Dependencies

    private let screenSelector = ScreenSelector.shared
    private let soundSelector = SoundSelector.shared
    private let claudeDirSelector = ClaudeDirSelector.shared

    // MARK: - Geometry

    let geometry: NotchGeometry
    let spacing: CGFloat = 12
    let hasPhysicalNotch: Bool

    var deviceNotchRect: CGRect { geometry.deviceNotchRect }
    var screenRect: CGRect { geometry.screenRect }
    var windowHeight: CGFloat { geometry.windowHeight }

    /// Dynamic opened size based on content type
    var openedSize: CGSize {
        switch contentType {
        case .chat:
            // Large size for chat view
            return CGSize(
                width: min(screenRect.width * 0.5, 600),
                height: 580
            )
        case .menu:
            // Base height covers all static rows (Back, 3 picker rows, 3 toggles,
            // Accessibility, Update, GitHub, Quit + 4 dividers + padding).
            // Picker expansion deltas added on top when expanded.
            return CGSize(
                width: min(screenRect.width * 0.4, 480),
                height: 540
                    + screenSelector.expandedPickerHeight
                    + soundSelector.expandedPickerHeight
                    + claudeDirSelector.expandedPickerHeight
            )
        case .instances:
            return CGSize(
                width: min(screenRect.width * 0.44, 520),
                height: 390
            )
        case .todos:
            return CGSize(
                width: min(screenRect.width * 0.48, 560),
                height: min(screenRect.height * 0.72, 660)
            )
        }
    }

    // MARK: - Animation

    var animation: Animation {
        .easeOut(duration: 0.25)
    }

    // MARK: - Private

    private var cancellables = Set<AnyCancellable>()
    private let events = EventMonitors.shared
    private var hoverTimer: DispatchWorkItem?

    // MARK: - Initialization

    init(deviceNotchRect: CGRect, screenRect: CGRect, windowHeight: CGFloat, hasPhysicalNotch: Bool) {
        self.geometry = NotchGeometry(
            deviceNotchRect: deviceNotchRect,
            screenRect: screenRect,
            windowHeight: windowHeight
        )
        self.hasPhysicalNotch = hasPhysicalNotch
        setupEventHandlers()
        observeSelectors()
    }

    private func observeSelectors() {
        screenSelector.$isPickerExpanded
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        soundSelector.$isPickerExpanded
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        claudeDirSelector.$isPickerExpanded
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    // MARK: - Event Handling

    private func setupEventHandlers() {
        events.mouseLocation
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] location in
                self?.handleMouseMove(location)
            }
            .store(in: &cancellables)

        events.mouseDown
            .sink { [weak self] event in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handleMouseDown(event)
                    }
                } else {
                    DispatchQueue.main.async {
                        self?.handleMouseDown(event)
                    }
                }
            }
            .store(in: &cancellables)
    }

    /// Whether we're in chat mode (sticky behavior)
    private var isInChatMode: Bool {
        if case .chat = contentType { return true }
        return false
    }

    /// The chat session we're viewing (persists across close/open)
    private var currentChatSession: SessionState?

    private func handleMouseMove(_ location: CGPoint) {
        let inNotch = geometry.isPointInNotch(location)
        let inOpened = status == .opened && geometry.isPointInOpenedPanel(location, size: openedSize)

        let newHovering = inNotch || inOpened

        // Only update if changed to prevent unnecessary re-renders
        guard newHovering != isHovering else { return }

        isHovering = newHovering

        // Cancel any pending hover timer
        hoverTimer?.cancel()
        hoverTimer = nil

        // Start hover timer to auto-expand after 1 second
        if isHovering && (status == .closed || status == .popping) {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self, self.isHovering else { return }
                self.notchOpen(reason: .hover)
            }
            hoverTimer = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: workItem)
        }
    }

    private static func isInteractiveAuxiliaryWindow(_ window: NSWindow) -> Bool {
        guard window.isVisible, !(window is NotchPanel) else { return false }
        let className = NSStringFromClass(type(of: window))
        if className.contains("ToolTip") || className.contains("Tooltip") || className.contains("StatusBar") {
            return false
        }
        return true
    }

    private static func isTransientPopoverWindow(_ window: NSWindow) -> Bool {
        guard window.isVisible, !(window is NotchPanel) else { return false }
        let className = NSStringFromClass(type(of: window))
        if className.contains("ToolTip") || className.contains("Tooltip") || className.contains("StatusBar") {
            return false
        }
        return className.contains("Popover")
            || className.contains("Popup")
            || className.contains("MenuWindow")
            || className.contains("Calendar")
            || className.contains("DatePicker")
    }

    private func handleMouseDown(_ event: NSEvent) {
        let location = NSEvent.mouseLocation

        switch status {
        case .opened:
            // Never collapse the notch when clicking inside any auxiliary window of VibeNotch
            // (e.g. SwiftUI .popover / 定时提醒弹窗, DatePicker calendar, NSMenu, floating todo window).
            if let eventWindow = event.window, Self.isInteractiveAuxiliaryWindow(eventWindow) {
                return
            }

            if NSApp.windows.contains(where: { Self.isInteractiveAuxiliaryWindow($0) && $0.frame.contains(location) }) {
                return
            }

            // If a popover / transient child window is currently open above the notch
            // (such as the reminder picker or DatePicker popup), let an outside click
            // dismiss only the popover without collapsing the entire Dynamic Island.
            let hasAttachedPopover = NSApp.windows.contains { window in
                if let panel = window as? NotchPanel {
                    return (panel.childWindows ?? []).contains(where: Self.isTransientPopoverWindow)
                }
                return Self.isTransientPopoverWindow(window)
            }
            if hasAttachedPopover {
                return
            }

            if geometry.isPointOutsidePanel(location, size: openedSize) {
                notchClose()
                // Re-post the click so it reaches the window/app behind us
                repostClickAt(location)
            } else if geometry.notchScreenRect.contains(location) {
                // Clicking notch while opened - only close if NOT in chat/todos interactive header
                if !isInChatMode && contentType != .todos {
                    // Let header tab buttons handle clicks cleanly
                }
            }
        case .closed, .popping:
            if geometry.isPointInNotch(location) {
                notchOpen(reason: .click)
            }
        }
    }

    /// Re-posts a mouse click at the given screen location so it reaches windows behind us
    private func repostClickAt(_ location: CGPoint) {
        // Small delay to let the window's ignoresMouseEvents update
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            // Convert to CGEvent coordinate system (screen coordinates with Y from top-left of primary screen)
            guard let screen = NSScreen.screens.first ?? NSScreen.main else { return }
            let screenHeight = screen.frame.height
            let cgPoint = CGPoint(x: location.x, y: screenHeight - location.y)

            // Create and post mouse down event
            if let mouseDown = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseDown,
                mouseCursorPosition: cgPoint,
                mouseButton: .left
            ) {
                mouseDown.post(tap: .cghidEventTap)
            }

            // Create and post mouse up event
            if let mouseUp = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseUp,
                mouseCursorPosition: cgPoint,
                mouseButton: .left
            ) {
                mouseUp.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: - Actions

    func notchOpen(reason: NotchOpenReason = .unknown) {
        openReason = reason
        status = .opened

        if reason == .notification {
            currentChatSession = nil
            contentType = .instances
            return
        }

        // Default to Todos when user clicks or hovers the top notch
        if contentType == .menu || isInChatMode {
            currentChatSession = nil
            contentType = .todos
        }
    }

    func notchClose() {
        currentChatSession = nil
        status = .closed
        contentType = .todos
    }

    func notchPop() {
        guard status == .closed else { return }
        status = .popping
    }

    func notchUnpop() {
        guard status == .popping else { return }
        status = .closed
    }

    func toggleMenu() {
        contentType = contentType == .menu ? .todos : .menu
    }

    func showInstances() {
        currentChatSession = nil
        contentType = .instances
    }

    func showTodos() {
        currentChatSession = nil
        contentType = .todos
        if status != .opened {
            notchOpen(reason: .click)
        }
    }

    func showChat(for session: SessionState) {
        // Avoid unnecessary updates if already showing this chat
        if case .chat(let current) = contentType, current.sessionId == session.sessionId {
            return
        }
        contentType = .chat(session)
    }

    /// Go back to instances list and clear saved chat state
    func exitChat() {
        currentChatSession = nil
        contentType = .instances
    }

    /// Perform boot animation: expand briefly then collapse
    func performBootAnimation() {
        notchOpen(reason: .boot)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self, self.openReason == .boot else { return }
            self.notchClose()
        }
    }
}
