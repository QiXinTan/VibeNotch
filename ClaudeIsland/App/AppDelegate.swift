//
//  AppDelegate.swift
//  VibeNotchMulti (Fork of farouqaldori/vibe-notch)
//
//  Always-on-top Dynamic Island lifecycle, Menu Bar backup status item, and global hotkeys
//

import AppKit
import Carbon
import Combine
import SwiftUI

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowManager: WindowManager?
    private var screenObserver: ScreenObserver?
    private var statusItem: NSStatusItem?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var cancellables = Set<AnyCancellable>()
    private var distributedReopenObserver: NSObjectProtocol?

    private static let reopenNotificationName = Notification.Name("com.vibenotch.multi.reopen")

    static var shared: AppDelegate?

    var windowController: NotchWindowController? {
        windowManager?.windowController
    }

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !ensureSingleInstance() {
            NSApplication.shared.terminate(nil)
            return
        }

        // Accessory policy allows NotchPanel to float cleanly above fullscreen apps & all Spaces
        NSApplication.shared.setActivationPolicy(.accessory)
        setupEditMenu()
        // Re-assert Edit menu on next run-loop turn after SwiftUI finishes Settings scene menu initialization
        DispatchQueue.main.async { [weak self] in
            self?.setupEditMenu()
        }

        windowManager = WindowManager()
        _ = windowManager?.setupNotchWindow()

        screenObserver = ScreenObserver { [weak self] in
            self?.handleScreenChange()
        }

        setupStatusItem()
        setupGlobalHotKeys()
        observeStatusUpdates()

        // Garbage-collect fold/note UI keys belonging to permanently deleted todos/subtasks (undo-safe at launch)
        let loadedItems = TodoStore.shared.items
        TodoFoldStateStore.shared.pruneOrphanedIds(
            validTodoIds: Set(loadedItems.map(\.id)),
            validSubtaskIds: Set(loadedItems.flatMap { $0.subtasks.map(\.id) })
        )

        TaskReminderManager.shared.start()
        PowerSleepManager.shared.start()
        distributedReopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.reopenNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.wakeAndOpenFromReopen()
            }
        }
        if FloatingTodoWindowController.shared.wasOpenOnLastQuit {
            FloatingTodoWindowController.shared.show(activate: false)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        wakeAndOpenFromReopen()
        return true
    }

    @MainActor
    func wakeAndOpenFromReopen() {
        PowerSleepManager.shared.wakeIfNeeded()
        EventMonitors.shared.restartMonitorsAfterWake(trackMouseMove: !PowerSleepManager.shared.disableHoverWake)
        _ = windowManager?.setupNotchWindow()

        if FloatingTodoWindowController.shared.isVisible {
            FloatingTodoWindowController.shared.show(activate: true)
        } else if let wc = windowController {
            wc.viewModel.showTodos()
            wc.window?.orderFrontRegardless()
            wc.window?.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        updateStatusItem()
    }

    @MainActor
    func refreshAfterSystemWake() {
        _ = windowManager?.setupNotchWindow()
        updateStatusItem()
    }

    private func handleScreenChange() {
        _ = windowManager?.setupNotchWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = distributedReopenObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedReopenObserver = nil
        }
        PowerSleepManager.shared.stop()
        TaskReminderManager.shared.stop()
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        if let handler = hotKeyHandlerRef {
            RemoveEventHandler(handler)
        }
        screenObserver = nil

        // Drain all async background persistence queues before exit so no recent note/diary/edit is lost
        TodoStore.shared.flushSync()
        DiaryStore.shared.flushSync()
        RecentProjectsStore.shared.flushSync()
        TaskRewardEngine.shared.flushSync()
        UserDefaults.standard.synchronize()
    }

    // MARK: - Edit Menu (for Cmd+C/V/A/Z in Todo & Chat inputs)

    private func setupEditMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "退出 VibeNotch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu

        NSApplication.shared.mainMenu = mainMenu
    }

    // MARK: - Menu Bar Backup Status Item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statusItem = item
        updateStatusItem()
    }

    private func observeStatusUpdates() {
        TodoStore.shared.$items
            .map { items in items.reduce(into: 0) { if !$1.isCompleted { $0 += 1 } } }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
            }
            .store(in: &cancellables)

        FloatingTodoWindowController.shared.$isVisible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
            }
            .store(in: &cancellables)

        PowerSleepManager.shared.$isHibernating
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateStatusItem()
            }
            .store(in: &cancellables)
    }

    @MainActor
    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }

        let isHibernating = PowerSleepManager.shared.isHibernating
        let todos = TodoStore.shared.pendingCount

        var parts: [String] = []
        if isHibernating {
            parts.append("🌙🐱")
            if todos > 0 { parts.append("\(todos)") }
        } else {
            if todos > 0 {
                parts.append("🐱\(todos)")
            } else {
                parts.append("🐾")
            }
        }
        button.title = " " + parts.joined(separator: " ")

        let menu = NSMenu()
        let memMB = String(format: "%.0f MB", PowerSleepManager.currentMemoryFootprintMB())
        let modeText = isHibernating ? "休眠省电中" : "运行中"

        let summary = NSMenuItem(
            title: "VibeNotch 猫猫记事本 · \(modeText) · 待办 \(todos) · 内存 \(memMB)",
            action: nil,
            keyEquivalent: ""
        )
        summary.isEnabled = false
        menu.addItem(summary)
        menu.addItem(.separator())

        let toggleItem = NSMenuItem(title: "展开 / 收起灵动岛 (⌥⇧N)", action: #selector(menuToggleNotch), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let floatTitle = FloatingTodoWindowController.shared.isVisible ? "关闭桌面浮窗 (⌥⇧F)" : "打开桌面浮窗 (⌥⇧F)"
        let floatItem = NSMenuItem(title: floatTitle, action: #selector(menuToggleFloatingWindow), keyEquivalent: "")
        floatItem.target = self
        menu.addItem(floatItem)

        let todosItem = NSMenuItem(title: "打开「我的待办」(⌥⇧T)", action: #selector(menuOpenTodos), keyEquivalent: "")
        todosItem.target = self
        menu.addItem(todosItem)

        let diaryItem = NSMenuItem(title: "打开「每日日记」(⌥⇧J)", action: #selector(menuOpenDiary), keyEquivalent: "")
        diaryItem.target = self
        menu.addItem(diaryItem)

        let sleepTitle = isHibernating ? "☀️ 唤醒并打开待办" : "🌙 立即休眠（释放内存 & 省电）"
        let sleepItem = NSMenuItem(title: sleepTitle, action: #selector(menuToggleSleep), keyEquivalent: "")
        sleepItem.target = self
        menu.addItem(sleepItem)

        let wallpaperItem = NSMenuItem(title: "更换猫猫背景 / 壁纸…", action: #selector(menuOpenWallpaperSettings), keyEquivalent: "")
        wallpaperItem.target = self
        menu.addItem(wallpaperItem)

        let settingsItem = NSMenuItem(title: "打开设置（壁纸 / 休眠 / 屏幕 / 提示音）", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 VibeNotch", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    @objc private func menuToggleNotch() {
        Task { @MainActor in
            guard let vm = windowController?.viewModel else { return }
            if vm.status == .opened {
                vm.notchClose()
            } else {
                vm.showTodos()
            }
        }
    }

    @objc private func menuToggleFloatingWindow() {
        Task { @MainActor in
            FloatingTodoWindowController.shared.toggle()
            updateStatusItem()
        }
    }

    @objc private func menuToggleSleep() {
        Task { @MainActor in
            if PowerSleepManager.shared.isHibernating {
                PowerSleepManager.shared.wakeIfNeeded()
                windowController?.viewModel.showTodos()
            } else {
                PowerSleepManager.shared.hibernateNow(closeOpenWindows: true)
            }
            updateStatusItem()
        }
    }

    @objc private func menuOpenTodos() {
        Task { @MainActor in
            windowController?.viewModel.showTodos()
        }
    }

    @objc private func menuOpenDiary() {
        Task { @MainActor in
            PowerSleepManager.shared.wakeIfNeeded()
            if FloatingTodoWindowController.shared.isVisible {
                FloatingTodoWindowController.shared.show(activate: true, tab: .diary)
            } else {
                windowController?.viewModel.showDiary()
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    @objc private func menuOpenWallpaperSettings() {
        Task { @MainActor in
            PowerSleepManager.shared.wakeIfNeeded()
            ThemeWallpaperManager.shared.reloadCustomWallpapers()
            ThemeWallpaperManager.shared.isPickerExpanded = true
            guard let vm = windowController?.viewModel else { return }
            vm.contentType = .menu
            if vm.status != .opened {
                vm.notchOpen(reason: .click)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func menuOpenSettings() {
        Task { @MainActor in
            guard let vm = windowController?.viewModel else { return }
            vm.contentType = .menu
            if vm.status != .opened {
                vm.notchOpen(reason: .click)
            }
        }
    }

    @objc private func menuQuit() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Global HotKeys (⌥⇧N toggle notch, ⌥⇧T open todos)

    private func setupGlobalHotKeys() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, _) -> OSStatus in
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if status == noErr {
                    let triggeredId = hotKeyID.id
                    Task { @MainActor in
                        if triggeredId == 1 {
                            AppDelegate.shared?.menuToggleNotch()
                        } else if triggeredId == 2 {
                            AppDelegate.shared?.menuOpenTodos()
                        } else if triggeredId == 3 {
                            AppDelegate.shared?.menuToggleFloatingWindow()
                        } else if triggeredId == 4 {
                            AppDelegate.shared?.menuOpenDiary()
                        }
                    }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &hotKeyHandlerRef
        )

        let signature: OSType = 0x564E4D48 // 'VNMH'
        let mods = UInt32(optionKey | shiftKey)

        // ⌥⇧N -> Toggle Dynamic Island
        var ref1: EventHotKeyRef?
        if RegisterEventHotKey(UInt32(kVK_ANSI_N), mods, EventHotKeyID(signature: signature, id: 1), GetApplicationEventTarget(), 0, &ref1) == noErr, let ref1 {
            hotKeyRefs.append(ref1)
        }

        // ⌥⇧T -> Open My Todos inside Dynamic Island
        var ref2: EventHotKeyRef?
        if RegisterEventHotKey(UInt32(kVK_ANSI_T), mods, EventHotKeyID(signature: signature, id: 2), GetApplicationEventTarget(), 0, &ref2) == noErr, let ref2 {
            hotKeyRefs.append(ref2)
        }

        // ⌥⇧F -> Toggle Desktop Floating Todo Window
        var ref3: EventHotKeyRef?
        if RegisterEventHotKey(UInt32(kVK_ANSI_F), mods, EventHotKeyID(signature: signature, id: 3), GetApplicationEventTarget(), 0, &ref3) == noErr, let ref3 {
            hotKeyRefs.append(ref3)
        }

        // ⌥⇧J -> Open Daily Diary (Journal)
        var ref4: EventHotKeyRef?
        if RegisterEventHotKey(UInt32(kVK_ANSI_J), mods, EventHotKeyID(signature: signature, id: 4), GetApplicationEventTarget(), 0, &ref4) == noErr, let ref4 {
            hotKeyRefs.append(ref4)
        }
    }

    private func ensureSingleInstance() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.vibenotch.multi"
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == bundleID
        }
        if runningApps.count > 1 {
            DistributedNotificationCenter.default().postNotificationName(
                Self.reopenNotificationName,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            if let existing = runningApps.first(where: { $0.processIdentifier != getpid() }) {
                existing.activate()
            }
            return false
        }
        return true
    }
}
