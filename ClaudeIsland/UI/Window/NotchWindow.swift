//
//  NotchWindow.swift
//  ClaudeIsland
//
//  Transparent window that overlays the notch area
//  Following NotchDrop's approach: window ignores mouse events,
//  we use global event monitors to detect clicks/hovers
//

import AppKit

// Use NSPanel subclass for non-activating behavior
class NotchPanel: NSPanel {
    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        // Floating panel behavior
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true

        // Transparent configuration
        isOpaque = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        backgroundColor = .clear
        hasShadow = false

        // CRITICAL: Prevent window from moving during space switches
        isMovable = false

        // Window behavior - stays on all spaces, above menu bar
        collectionBehavior = [
            .fullScreenAuxiliary,
            .stationary,
            .canJoinAllSpaces,
            .ignoresCycle
        ]

        // Above the menu bar
        level = .mainMenu + 3

        // Enable tooltips even when app is inactive (needed for panel windows)
        allowsToolTipsWhenApplicationIsInactive = true

        // CRITICAL: Window ignores ALL mouse events
        // This allows clicks to pass through to the menu bar
        // We use global event monitors to detect hover/clicks on the notch area
        ignoresMouseEvents = true

        isReleasedWhenClosed = true
        acceptsMouseMovedEvents = false
    }

    private var isTrackingInsideMouseDown = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // MARK: - Click-through for areas outside the panel content

    override func sendEvent(_ event: NSEvent) {
        let isMouseDown = (event.type == .leftMouseDown || event.type == .rightMouseDown)
        let isMouseUp = (event.type == .leftMouseUp || event.type == .rightMouseUp)

        // If a mouse-down started inside the panel (e.g., dragging a task card or subtask),
        // ALWAYS deliver the matching mouse-up to SwiftUI even if cursor strayed outside the panel!
        if isMouseUp && isTrackingInsideMouseDown {
            isTrackingInsideMouseDown = false
            super.sendEvent(event)
            return
        }

        if isMouseDown || isMouseUp {
            // Get the location in window coordinates
            let locationInWindow = event.locationInWindow

            // Check if any view wants to handle this event
            if let contentView = self.contentView,
               contentView.hitTest(locationInWindow) == nil {
                // While a child popover (e.g. 定时提醒弹窗) is open, let macOS dismiss
                // the popover cleanly without setting ignoresMouseEvents = true or reposting clicks.
                let hasChildPopover = (self.childWindows ?? []).contains { child in
                    guard child.isVisible else { return false }
                    let cls = NSStringFromClass(type(of: child))
                    return !cls.contains("ToolTip") && !cls.contains("Tooltip")
                }
                if hasChildPopover {
                    super.sendEvent(event)
                    return
                }

                // No view wants this event - pass it through to windows behind
                // by temporarily ignoring mouse events and re-posting
                isTrackingInsideMouseDown = false
                let screenLocation = convertPoint(toScreen: locationInWindow)
                ignoresMouseEvents = true

                // Re-post the event after a tiny delay
                DispatchQueue.main.async { [weak self] in
                    self?.repostMouseEvent(event, at: screenLocation)
                }
                return
            }

            if isMouseDown {
                isTrackingInsideMouseDown = true
            }

            // Clicking inside the opened panel ensures VibeNotch is key so ⌘Z / ⇧⌘Z / Esc work immediately
            if event.type == .leftMouseDown && (!NSApp.isActive || !self.isKeyWindow) {
                NSApp.activate(ignoringOtherApps: true)
                self.makeKey()
            }
        }

        super.sendEvent(event)
    }

    private func repostMouseEvent(_ event: NSEvent, at screenLocation: NSPoint) {
        // Convert to CGEvent coordinate system (Y from top of primary screen)
        guard let screen = NSScreen.screens.first ?? NSScreen.main else { return }
        let screenHeight = screen.frame.height
        let cgPoint = CGPoint(x: screenLocation.x, y: screenHeight - screenLocation.y)

        let mouseType: CGEventType
        switch event.type {
        case .leftMouseDown: mouseType = .leftMouseDown
        case .leftMouseUp: mouseType = .leftMouseUp
        case .rightMouseDown: mouseType = .rightMouseDown
        case .rightMouseUp: mouseType = .rightMouseUp
        default: return
        }

        let mouseButton: CGMouseButton = event.type == .rightMouseDown || event.type == .rightMouseUp ? .right : .left

        if let cgEvent = CGEvent(
            mouseEventSource: nil,
            mouseType: mouseType,
            mouseCursorPosition: cgPoint,
            mouseButton: mouseButton
        ) {
            cgEvent.post(tap: .cghidEventTap)
        }
    }
}
