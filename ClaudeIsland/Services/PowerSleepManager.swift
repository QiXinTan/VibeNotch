//
//  PowerSleepManager.swift
//  VibeNotchMulti
//
//  Smart Idle Sleep & One-Click Deep Hibernation Coordinator:
//  - Runs AI session polling strictly ON-DEMAND (only while viewing the "AI 状态" tab)
//  - Automatically hibernates after all panels close or when the display sleeps
//  - Stops global mouse-move hooks during hibernation / low-power mode (0 cursor wakeups)
//  - Releases hidden window GPU backing surfaces & purges transient session/chat caches
//  - Keeps exact-deadline scheduled reminders and instant click/hotkey wake 100% active
//

import AppKit
import Combine
import Darwin
import Foundation

@MainActor
final class PowerSleepManager: ObservableObject {
    static let shared = PowerSleepManager()

    @Published private(set) var isHibernating: Bool = false

    /// Automatically enter lightweight hibernation 30s after all panels are closed
    @Published var autoSleepEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoSleepEnabled, forKey: Self.autoSleepKey)
            if autoSleepEnabled {
                scheduleAutoSleepIfIdle()
            } else {
                autoSleepWork?.cancel()
                autoSleepWork = nil
                if isHibernating {
                    wakeIfNeeded()
                }
            }
        }
    }

    /// Low-power mode: disables global mouse-move hover tracking (click notch or press ⌥⇧N / ⌥⇧F to wake)
    @Published var disableHoverWake: Bool {
        didSet {
            UserDefaults.standard.set(disableHoverWake, forKey: Self.disableHoverKey)
            syncMouseMoveMonitor()
        }
    }

    private static let autoSleepKey = "vibenotch.power.autoSleepEnabled"
    private static let disableHoverKey = "vibenotch.power.disableHoverWake"

    private var isNotchOpened = false
    private var isNotchShowingAI = false
    private var isFloatingWindowVisible = false
    private var isDeepHibernating = false
    private var autoSleepWork: DispatchWorkItem?
    private var workspaceObservers: [NSObjectProtocol] = []

    private init() {
        let savedAutoSleep = UserDefaults.standard.object(forKey: Self.autoSleepKey) as? Bool ?? true
        let savedDisableHover = UserDefaults.standard.object(forKey: Self.disableHoverKey) as? Bool ?? false
        self.autoSleepEnabled = savedAutoSleep
        self.disableHoverWake = savedDisableHover
    }

    func start() {
        guard workspaceObservers.isEmpty else { return }

        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hibernateNow(closeOpenWindows: false)
            }
        }
        let resignObs = nc.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.hibernateNow(closeOpenWindows: false)
            }
        }
        let screenWakeObs = nc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleSystemWake()
            }
        }
        let systemWakeObs = nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleSystemWake()
            }
        }
        let sessionActiveObs = nc.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleSystemWake()
            }
        }
        workspaceObservers = [sleepObs, resignObs, screenWakeObs, systemWakeObs, sessionActiveObs]

        syncMouseMoveMonitor()
        scheduleAutoSleepIfIdle()
    }

    func stop() {
        autoSleepWork?.cancel()
        autoSleepWork = nil
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    // MARK: - Panel Lifecycle Hooks

    func updateNotchState(opened: Bool, showingAI: Bool) {
        isNotchOpened = opened
        isNotchShowingAI = opened && showingAI

        if opened {
            wakeIfNeeded()
        } else {
            scheduleAutoSleepIfIdle()
        }

        syncAIMonitoring()
        TaskReminderManager.shared.setVisibleWindowActive(isNotchOpened || isFloatingWindowVisible)
    }

    func updateFloatingWindowState(visible: Bool) {
        isFloatingWindowVisible = visible

        if visible {
            wakeIfNeeded()
        } else {
            scheduleAutoSleepIfIdle()
        }

        TaskReminderManager.shared.setVisibleWindowActive(isNotchOpened || isFloatingWindowVisible)
    }

    // MARK: - Sleep & Wake Transitions

    /// Automatically restores hover/click responsiveness when display wakes or Mac unlocks
    func handleSystemWake() {
        isDeepHibernating = false
        isHibernating = false
        EventMonitors.shared.restartMonitorsAfterWake(trackMouseMove: !disableHoverWake)
        AppDelegate.shared?.refreshAfterSystemWake()
        scheduleAutoSleepIfIdle()
    }

    func wakeIfNeeded() {
        autoSleepWork?.cancel()
        autoSleepWork = nil

        if isHibernating || isDeepHibernating {
            isDeepHibernating = false
            isHibernating = false
        }
        syncMouseMoveMonitor()
        RecentProjectsStore.shared.refreshIfStale()
        TaskReminderManager.shared.setVisibleWindowActive(isNotchOpened || isFloatingWindowVisible)
    }

    /// Immediately enters Deep Hibernation: closes panels (optional), stops mouse-move tracking & AI polling,
    /// releases hidden GPU/SwiftUI trees, and purges cached session/chat memory.
    func hibernateNow(closeOpenWindows: Bool = true) {
        autoSleepWork?.cancel()
        autoSleepWork = nil

        if closeOpenWindows {
            if let vm = AppDelegate.shared?.windowController?.viewModel, vm.status != .closed {
                vm.notchClose()
            }
            if FloatingTodoWindowController.shared.isVisible {
                FloatingTodoWindowController.shared.hide(releaseImmediately: true)
            } else {
                FloatingTodoWindowController.shared.releaseHiddenWindowIfNeeded()
            }
            isNotchOpened = false
            isNotchShowingAI = false
            isFloatingWindowVisible = false
        } else if !isFloatingWindowVisible {
            FloatingTodoWindowController.shared.releaseHiddenWindowIfNeeded()
        }

        isDeepHibernating = true
        isHibernating = true

        // 1. Stop global mouse-move monitor (click-on-notch & hotkeys ⌥⇧N / ⌥⇧F remain active!)
        EventMonitors.shared.setMouseMoveTrackingEnabled(false)

        // 2. Stop AI polling & purge cached session/chat memory
        MultiHarnessMonitor.shared.pauseAndPurgeCache()
        ChatHistoryManager.shared.purgeInactiveCache()
        Task {
            await SessionStore.shared.stopPeriodicStatusCheck()
        }

        // 3. Flush pending debounced note saves & stop UI countdown timer
        TodoStore.shared.flushPendingSave()
        TaskReminderManager.shared.setVisibleWindowActive(false)
    }

    private func scheduleAutoSleepIfIdle() {
        autoSleepWork?.cancel()
        autoSleepWork = nil

        guard autoSleepEnabled, !isNotchOpened, !isFloatingWindowVisible else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isNotchOpened, !self.isFloatingWindowVisible else { return }
            self.enterIdleSleep()
        }
        autoSleepWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 25.0, execute: work)
    }

    /// Lightweight automatic idle sleep: frees caches & hidden window surfaces while keeping hover-wake if enabled
    private func enterIdleSleep() {
        guard !isNotchOpened && !isFloatingWindowVisible else { return }
        isHibernating = true

        // Release hidden floating window SwiftUI/CoreAnimation backing store
        FloatingTodoWindowController.shared.releaseHiddenWindowIfNeeded()

        // Purge AI polling & chat history memory
        MultiHarnessMonitor.shared.pauseAndPurgeCache()
        ChatHistoryManager.shared.purgeInactiveCache()
        Task {
            await SessionStore.shared.stopPeriodicStatusCheck()
        }

        // Flush pending debounced note saves & stop mouse-move hook if user enabled Low-Power mode
        TodoStore.shared.flushPendingSave()
        syncMouseMoveMonitor()
        TaskReminderManager.shared.setVisibleWindowActive(false)
    }

    private func syncAIMonitoring() {
        if isNotchShowingAI {
            MultiHarnessMonitor.shared.start(interval: 3.0)
            Task {
                await SessionStore.shared.startPeriodicStatusCheck()
            }
        } else {
            MultiHarnessMonitor.shared.stop()
            Task {
                await SessionStore.shared.stopPeriodicStatusCheck()
            }
        }
    }

    private func syncMouseMoveMonitor() {
        // Never monitor global mouse moves while deep-hibernating or when Low-Power mode is enabled
        let shouldTrackHover = !disableHoverWake && !isDeepHibernating
        EventMonitors.shared.setMouseMoveTrackingEnabled(shouldTrackHover)
    }

    // MARK: - Live Physical Memory Footprint Diagnostic (Matches macOS Activity Monitor)

    static func currentMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}
