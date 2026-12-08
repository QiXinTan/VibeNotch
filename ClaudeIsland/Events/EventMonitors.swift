//
//  EventMonitors.swift
//  ClaudeIsland
//
//  Singleton that aggregates global event monitors with hibernation-aware mouse-move gating:
//  - Always keeps lightweight .leftMouseDown so clicking the physical notch wakes immediately
//  - Toggles .mouseMoved off during Deep Hibernation / Low-Power mode (zero cursor wakeups!)
//  - Omits global .leftMouseDragged to eliminate high-frequency drag wakeups across other apps
//

import AppKit
import Combine

class EventMonitors {
    static let shared = EventMonitors()

    let mouseLocation = CurrentValueSubject<CGPoint, Never>(.zero)
    let mouseDown = PassthroughSubject<NSEvent, Never>()

    private var mouseMoveMonitor: EventMonitor?
    private var mouseDownMonitor: EventMonitor?
    private var isMouseMoveActive = false

    private init() {
        setupMonitors()
    }

    private func setupMonitors() {
        mouseMoveMonitor = EventMonitor(mask: .mouseMoved) { [weak self] _ in
            self?.mouseLocation.send(NSEvent.mouseLocation)
        }

        mouseDownMonitor = EventMonitor(mask: .leftMouseDown) { [weak self] event in
            self?.mouseDown.send(event)
        }
        mouseDownMonitor?.start()
    }

    func setMouseMoveTrackingEnabled(_ enabled: Bool) {
        guard enabled != isMouseMoveActive else { return }
        isMouseMoveActive = enabled
        if enabled {
            mouseMoveMonitor?.start()
        } else {
            mouseMoveMonitor?.stop()
        }
    }

    /// Re-arms global event monitors after sleep/lock/reopen so hover and click wake never go stale.
    func restartMonitorsAfterWake(trackMouseMove: Bool) {
        mouseDownMonitor?.stop()
        mouseDownMonitor?.start()

        mouseMoveMonitor?.stop()
        isMouseMoveActive = trackMouseMove
        if trackMouseMove {
            mouseMoveMonitor?.start()
        }
    }

    deinit {
        mouseMoveMonitor?.stop()
        mouseDownMonitor?.stop()
    }
}
