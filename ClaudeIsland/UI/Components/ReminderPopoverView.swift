//
//  ReminderPopoverView.swift
//  VibeNotchMulti
//
//  Minimalist dark-glass scheduled reminder badge pill & 1-click preset / custom time popover
//

import SwiftUI

struct ReminderBadgePill: View {
    let reminderAt: Date
    let isFired: Bool
    var compact: Bool = false
    let onTap: () -> Void

    @ObservedObject private var reminderManager = TaskReminderManager.shared

    private var isDue: Bool {
        isFired || reminderAt <= reminderManager.clockTick
    }

    private var label: String {
        ReminderDateFormatter.shortLabel(for: reminderAt, now: reminderManager.clockTick)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 2.5) {
                Image(systemName: isDue ? "bell.badge.fill" : "bell.fill")
                    .font(.system(size: compact ? 8 : 8.5, weight: .semibold))
                Text(label)
                    .font(.system(size: compact ? 8.5 : 9, weight: .semibold, design: .monospaced))
            }
            .foregroundColor(isDue ? .black : TerminalColors.amber.opacity(0.95))
            .padding(.horizontal, compact ? 4.5 : 5.5)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(isDue ? TerminalColors.amber : TerminalColors.amber.opacity(0.14))
            .overlay(
                Capsule()
                    .strokeBorder(TerminalColors.amber.opacity(isDue ? 0.9 : 0.32), lineWidth: 0.6)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("定时提醒：\(ReminderDateFormatter.fullLabel(for: reminderAt))（点击修改或清除）")
    }
}

struct ReminderPickerPopover: View {
    let currentReminder: Date?
    let onSave: (Date?) -> Void
    let onDismiss: () -> Void

    @State private var pickedDate: Date
    @State private var quickText: String = ""
    @FocusState private var isQuickFocused: Bool

    init(
        currentReminder: Date?,
        onSave: @escaping (Date?) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.currentReminder = currentReminder
        self.onSave = onSave
        self.onDismiss = onDismiss
        let defaultDate = currentReminder ?? Date().addingTimeInterval(30 * 60)
        _pickedDate = State(initialValue: max(defaultDate, Date().addingTimeInterval(60)))
    }

    private var quickParsedDate: Date? {
        ReminderDateFormatter.parseQuickInput(quickText)
    }

    private var smartEveningPreset: (label: String, date: Date) {
        let now = Date()
        let cal = Calendar.current
        var c18 = cal.dateComponents([.year, .month, .day], from: now)
        c18.hour = 18
        c18.minute = 0
        if let d18 = cal.date(from: c18), d18 > now.addingTimeInterval(10 * 60) {
            return ("今天 18:00", d18)
        }
        var c21 = cal.dateComponents([.year, .month, .day], from: now)
        c21.hour = 21
        c21.minute = 0
        if let d21 = cal.date(from: c21), d21 > now.addingTimeInterval(10 * 60) {
            return ("今晚 21:00", d21)
        }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
        var c9 = cal.dateComponents([.year, .month, .day], from: tomorrow)
        c9.hour = 9
        c9.minute = 0
        return ("明早 09:00", cal.date(from: c9) ?? tomorrow)
    }

    private var tomorrowMorningDate: Date {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86400)
        var comps = cal.dateComponents([.year, .month, .day], from: tomorrow)
        comps.hour = 9
        comps.minute = 0
        return cal.date(from: comps) ?? tomorrow
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Header
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "bell.badge")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(TerminalColors.amber)
                    Text("定时提醒")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }

                Spacer()

                if currentReminder != nil {
                    Button("清除") {
                        TaskHaptics.toggleFold()
                        onSave(nil)
                        onDismiss()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.red.opacity(0.85))
                }
            }

            if let cur = currentReminder {
                Text("当前：\(ReminderDateFormatter.fullLabel(for: cur))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(TerminalColors.amber.opacity(0.85))
            }

            // 1-click quick presets
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    presetChip("5分钟") { applyPreset(Date().addingTimeInterval(5 * 60)) }
                    presetChip("15分钟") { applyPreset(Date().addingTimeInterval(15 * 60)) }
                    presetChip("30分钟") { applyPreset(Date().addingTimeInterval(30 * 60)) }
                    presetChip("1小时") { applyPreset(Date().addingTimeInterval(60 * 60)) }
                }

                HStack(spacing: 5) {
                    presetChip("2小时") { applyPreset(Date().addingTimeInterval(120 * 60)) }
                    let evening = smartEveningPreset
                    presetChip(evening.label) { applyPreset(evening.date) }
                    if evening.label != "明早 09:00" {
                        presetChip("明早 09:00") { applyPreset(tomorrowMorningDate) }
                    }
                }
            }

            // Quick text entry (e.g. "10m", "1.5h", "14:30", "明天 9:00")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    TextField("快捷输入：10m / 1.5h / 14:30…", text: $quickText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundColor(.white)
                        .focused($isQuickFocused)
                        .onSubmit {
                            if let parsed = quickParsedDate {
                                applyPreset(parsed)
                            }
                        }

                    if let parsed = quickParsedDate {
                        Button("设定") {
                            applyPreset(parsed)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(TerminalColors.amber)
                        .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 7))

                if let parsed = quickParsedDate {
                    Text("将在 \(ReminderDateFormatter.fullLabel(for: parsed)) 提醒")
                        .font(.system(size: 9.5))
                        .foregroundColor(TerminalColors.amber.opacity(0.85))
                        .padding(.horizontal, 2)
                }
            }

            Divider()
                .background(Color.white.opacity(0.1))

            // Exact custom date & time picker
            HStack(spacing: 6) {
                DatePicker(
                    "",
                    selection: $pickedDate,
                    in: Date()...,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .controlSize(.small)

                Spacer(minLength: 2)

                Button {
                    applyPreset(pickedDate)
                } label: {
                    Text("确定")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.92))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 262)
        .preferredColorScheme(.dark)
    }

    private func presetChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.86))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4.5)
                .background(Color.white.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.6)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func applyPreset(_ date: Date) {
        TaskHaptics.toggleFold()
        onSave(date)
        onDismiss()
    }
}
