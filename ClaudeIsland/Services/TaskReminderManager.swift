//
//  TaskReminderManager.swift
//  VibeNotchMulti
//
//  Lightweight scheduled task reminder engine:
//  - Checks due reminders every 5s + on macOS wake from sleep (zero idle CPU)
//  - Fires gentle native Force Touch trackpad reminder pulse (zero speaker noise)
//  - Delivers BOTH optional macOS UNUserNotification AND a guaranteed sleek top-right
//    non-activating dark-glass reminder popup with instant Complete / Snooze / Dismiss actions
//

import AppKit
import Combine
import Foundation
import SwiftUI
import UserNotifications

struct FiredReminderAlert: Identifiable, Equatable {
    let id: String
    let itemId: String
    let subtaskId: String?
    let projectName: String
    let title: String
    let scheduledAt: Date
    let firedAt: Date

    static func makeId(itemId: String, subtaskId: String?) -> String {
        "\(itemId)::\(subtaskId ?? "main")"
    }
}

enum ReminderDateFormatter {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    private static let monthDayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    static func shortLabel(for date: Date, now: Date = Date()) -> String {
        let diff = date.timeIntervalSince(now)
        if diff <= 0 {
            return "已到点"
        }
        if diff < 3600 {
            let mins = max(1, Int(ceil(diff / 60.0)))
            return "\(mins)m"
        }
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return timeFormatter.string(from: date)
        }
        if cal.isDateInTomorrow(date) {
            return "明 \(timeFormatter.string(from: date))"
        }
        return monthDayTimeFormatter.string(from: date)
    }

    static func fullLabel(for date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return "今天 \(timeFormatter.string(from: date))"
        }
        if cal.isDateInTomorrow(date) {
            return "明天 \(timeFormatter.string(from: date))"
        }
        return monthDayTimeFormatter.string(from: date)
    }

    /// Parses human-friendly quick inputs like "10m", "30分", "1.5h", "2小时", "14:30", "明天 9:00"
    static func parseQuickInput(_ raw: String, now: Date = Date()) -> Date? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":")
            .lowercased()
        guard !trimmed.isEmpty else { return nil }

        // 1. Relative minutes: "10m", "10min", "10分", "10分钟", or bare integer <= 360
        if let mRange = trimmed.range(of: #"^(\d+(?:\.\d+)?)\s*(?:m|min|mins|分|分钟)$"#, options: .regularExpression) {
            let numStr = trimmed[mRange].replacingOccurrences(of: #"[^0-9.]"#, with: "", options: .regularExpression)
            if let mins = Double(numStr), mins > 0 {
                return now.addingTimeInterval(mins * 60.0)
            }
        }

        // 2. Relative hours: "1.5h", "2hr", "2小时", "2时"
        if let hRange = trimmed.range(of: #"^(\d+(?:\.\d+)?)\s*(?:h|hr|hrs|小时|时)$"#, options: .regularExpression) {
            let numStr = trimmed[hRange].replacingOccurrences(of: #"[^0-9.]"#, with: "", options: .regularExpression)
            if let hrs = Double(numStr), hrs > 0 {
                return now.addingTimeInterval(hrs * 3600.0)
            }
        }

        // 3. Explicit clock time: "[明天|明早] HH:mm"
        let isTomorrow = trimmed.contains("明天") || trimmed.contains("明早") || trimmed.contains("tomorrow")
        let clockCleaned = trimmed
            .replacingOccurrences(of: "明天", with: "")
            .replacingOccurrences(of: "明早", with: "")
            .replacingOccurrences(of: "今天", with: "")
            .replacingOccurrences(of: "今晚", with: "")
            .replacingOccurrences(of: "tomorrow", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let parts = clockCleaned.split(separator: ":")
        if parts.count == 2,
           let hour = Int(parts[0]), (0...23).contains(hour),
           let minute = Int(parts[1]), (0...59).contains(minute) {
            let cal = Calendar.current
            var comps = cal.dateComponents([.year, .month, .day], from: now)
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            if var candidate = cal.date(from: comps) {
                if isTomorrow || candidate <= now {
                    candidate = cal.date(byAdding: .day, value: 1, to: candidate) ?? candidate
                }
                return candidate
            }
        }

        return nil
    }
}

@MainActor
final class TaskReminderManager: ObservableObject {
    static let shared = TaskReminderManager()

    @Published private(set) var activeAlerts: [FiredReminderAlert] = []
    @Published private(set) var clockTick: Date = Date()

    /// Exact one-shot wall-clock deadline wakeup (ZERO polling wakeups when no reminders exist!)
    private var nextDeadlineWork: DispatchWorkItem?
    /// Lightweight 30s countdown tick ONLY while a Todo panel is visible AND active reminders exist
    private var uiTickTimer: Timer?
    private var isWindowVisible = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var systemClockObserver: NSObjectProtocol?
    private var storeCancellable: AnyCancellable?
    private var didRequestNotificationAuth = false
    private var toastPanelController: ReminderToastPanelController?

    private init() {}

    func start() {
        guard storeCancellable == nil else { return }

        // Automatically re-arm exact deadline whenever todos/reminders change
        storeCancellable = TodoStore.shared.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rescheduleNextDeadline()
                self?.syncUITickTimer()
            }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let wakeNames: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ]
        workspaceObservers = wakeNames.map { name in
            wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.checkDueReminders()
                }
            }
        }

        systemClockObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.checkDueReminders()
            }
        }

        checkDueReminders()
    }

    func stop() {
        nextDeadlineWork?.cancel()
        nextDeadlineWork = nil
        uiTickTimer?.invalidate()
        uiTickTimer = nil
        storeCancellable?.cancel()
        storeCancellable = nil
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        if let obs = systemClockObserver {
            NotificationCenter.default.removeObserver(obs)
            systemClockObserver = nil
        }
        toastPanelController?.hide()
    }

    func setVisibleWindowActive(_ active: Bool) {
        isWindowVisible = active
        if active {
            clockTick = Date()
        }
        syncUITickTimer()
    }

    private func hasAnyActiveScheduledReminder() -> Bool {
        for item in TodoStore.shared.items where !item.isCompleted {
            if item.reminderAt != nil { return true }
            if item.subtasks.contains(where: { !$0.isCompleted && $0.reminderAt != nil }) {
                return true
            }
        }
        return false
    }

    private func syncUITickTimer() {
        let shouldTick = isWindowVisible && hasAnyActiveScheduledReminder()
        if shouldTick {
            guard uiTickTimer == nil else { return }
            let t = Timer(timeInterval: 30.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.clockTick = Date()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            uiTickTimer = t
        } else {
            uiTickTimer?.invalidate()
            uiTickTimer = nil
        }
    }

    func rescheduleNextDeadline() {
        nextDeadlineWork?.cancel()
        nextDeadlineWork = nil

        let now = Date()
        var earliestDue: Date? = nil

        for item in TodoStore.shared.items where !item.isCompleted {
            if let due = item.reminderAt, !item.reminderFired {
                if earliestDue == nil || due < earliestDue! {
                    earliestDue = due
                }
            }
            for sub in item.subtasks where !sub.isCompleted {
                if let due = sub.reminderAt, !sub.reminderFired {
                    if earliestDue == nil || due < earliestDue! {
                        earliestDue = due
                    }
                }
            }
        }

        guard let nextDate = earliestDue else { return }
        let wait = max(0.3, nextDate.timeIntervalSince(now))
        let work = DispatchWorkItem { [weak self] in
            self?.checkDueReminders()
        }
        nextDeadlineWork = work
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + wait, execute: work)
    }

    func ensureNotificationAuthorization() {
        guard !didRequestNotificationAuth, Bundle.main.bundleIdentifier != nil else { return }
        didRequestNotificationAuth = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge]) { _, _ in }
    }

    func checkDueReminders() {
        let now = Date()
        if isWindowVisible {
            clockTick = now
        }

        let store = TodoStore.shared
        var newlyFired: [FiredReminderAlert] = []

        for item in store.items where !item.isCompleted {
            if let due = item.reminderAt, !item.reminderFired, due <= now {
                store.markReminderFired(itemId: item.id, subtaskId: nil)
                newlyFired.append(
                    FiredReminderAlert(
                        id: FiredReminderAlert.makeId(itemId: item.id, subtaskId: nil),
                        itemId: item.id,
                        subtaskId: nil,
                        projectName: item.projectName,
                        title: item.title,
                        scheduledAt: due,
                        firedAt: now
                    )
                )
            }

            for sub in item.subtasks where !sub.isCompleted {
                if let due = sub.reminderAt, !sub.reminderFired, due <= now {
                    store.markReminderFired(itemId: item.id, subtaskId: sub.id)
                    newlyFired.append(
                        FiredReminderAlert(
                            id: FiredReminderAlert.makeId(itemId: item.id, subtaskId: sub.id),
                            itemId: item.id,
                            subtaskId: sub.id,
                            projectName: item.projectName,
                            title: sub.title,
                            scheduledAt: due,
                            firedAt: now
                        )
                    )
                }
            }
        }

        rescheduleNextDeadline()
        syncUITickTimer()

        guard !newlyFired.isEmpty else { return }

        for alert in newlyFired {
            if !activeAlerts.contains(where: { $0.id == alert.id }) {
                activeAlerts.insert(alert, at: 0)
            }
            sendSystemNotificationIfAvailable(for: alert)
        }

        // Gentle native trackpad double-wave reminder tap (zero speaker noise!)
        TrackpadMusicEngine.shared.playReminderPulse()
        syncToastPanel()
    }

    func completeAlert(_ alert: FiredReminderAlert) {
        let store = TodoStore.shared
        if let item = store.items.first(where: { $0.id == alert.itemId }) {
            let isThreadFinal: Bool
            let isPinned: Bool
            if alert.subtaskId != nil {
                isThreadFinal = false
                isPinned = false
            } else {
                isThreadFinal = !item.subtasks.isEmpty
                isPinned = item.isPinned
            }
            let reward = TaskRewardEngine.shared.recordCompletion(
                isPromotingNext: false,
                isThreadFinalClear: isThreadFinal,
                isPinned: isPinned,
                isProjectCleared: false
            )
            TaskHaptics.playReward(reward, fromHold: false)
        }

        store.completeByIds(itemId: alert.itemId, subtaskId: alert.subtaskId)
        dismissAlert(itemId: alert.itemId, subtaskId: alert.subtaskId)
    }

    func snoozeAlert(_ alert: FiredReminderAlert, minutes: Int) {
        TaskHaptics.toggleFold()
        TodoStore.shared.snoozeReminder(itemId: alert.itemId, subtaskId: alert.subtaskId, minutes: minutes)
        dismissAlert(itemId: alert.itemId, subtaskId: alert.subtaskId)
    }

    func dismissAlert(itemId: String, subtaskId: String?) {
        let key = FiredReminderAlert.makeId(itemId: itemId, subtaskId: subtaskId)
        if activeAlerts.contains(where: { $0.id == key }) {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.90)) {
                activeAlerts.removeAll { $0.id == key }
            }
            syncToastPanel()
        }
    }

    func dismissAllAlerts(forItemId itemId: String) {
        if activeAlerts.contains(where: { $0.itemId == itemId }) {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.90)) {
                activeAlerts.removeAll { $0.itemId == itemId }
            }
            syncToastPanel()
        }
    }

    func dismissAll() {
        withAnimation(.easeOut(duration: 0.18)) {
            activeAlerts.removeAll()
        }
        syncToastPanel()
    }

    private func syncToastPanel() {
        if activeAlerts.isEmpty {
            toastPanelController?.hide()
        } else {
            if toastPanelController == nil {
                toastPanelController = ReminderToastPanelController(manager: self)
            }
            toastPanelController?.showOrResize(alertCount: min(activeAlerts.count, 3))
        }
    }

    private func sendSystemNotificationIfAvailable(for alert: FiredReminderAlert) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "⏰ 定时提醒 · \(alert.projectName)"
        content.body = alert.title
        // Keep silent (trackpad Taptic pulse handles tactile feedback with zero speaker noise!)
        content.sound = nil

        let req = UNNotificationRequest(
            identifier: "vibenotch.reminder.\(alert.id).\(Int(alert.firedAt.timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req) { _ in }
    }
}

// MARK: - Guaranteed Floating Top-Right Reminder Toast Panel (Non-Activating, Dark Glass)

@MainActor
private final class ReminderToastPanelController {
    private let panel: NSPanel
    private let width: CGFloat = 330

    init(manager: TaskReminderManager) {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 96),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isMovableByWindowBackground = true

        let host = NSHostingController(rootView: FloatingReminderToastView(manager: manager))
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = .clear
        p.contentViewController = host
        self.panel = p
    }

    func showOrResize(alertCount: Int) {
        let screen = ScreenSelector.shared.selectedScreen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        let targetHeight = CGFloat(max(1, alertCount)) * 88 + 16
        let originX = visible.maxX - width - 16
        let originY = visible.maxY - targetHeight - 14
        let frame = NSRect(x: originX, y: originY, width: width, height: targetHeight)

        panel.setFrame(frame, display: true, animate: panel.isVisible)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}

private struct FloatingReminderToastView: View {
    @ObservedObject var manager: TaskReminderManager

    var body: some View {
        VStack(spacing: 8) {
            ForEach(manager.activeAlerts.prefix(3)) { alert in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "bell.badge.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(TerminalColors.amber)

                        Text(alert.projectName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(TerminalColors.amber.opacity(0.92))
                            .lineLimit(1)

                        Text("· 定时提醒")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.45))

                        Spacer()

                        Button {
                            manager.dismissAlert(itemId: alert.itemId, subtaskId: alert.subtaskId)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.white.opacity(0.45))
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Text(alert.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.95))
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Button {
                            manager.completeAlert(alert)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("完成")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundColor(.black)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(TerminalColors.green)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            manager.snoozeAlert(alert, minutes: 10)
                        } label: {
                            Text("+10分")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.85))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color.white.opacity(0.11))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            manager.snoozeAlert(alert, minutes: 30)
                        } label: {
                            Text("+30分")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.75))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color.white.opacity(0.08))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button("知道了") {
                            manager.dismissAlert(itemId: alert.itemId, subtaskId: alert.subtaskId)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.48))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 13)
                        .fill(Color(red: 0.08, green: 0.085, blue: 0.105).opacity(0.96))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13)
                        .strokeBorder(TerminalColors.amber.opacity(0.55), lineWidth: 1.0)
                )
                .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
            }
        }
        .padding(8)
        .preferredColorScheme(.dark)
    }
}
