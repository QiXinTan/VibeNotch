//
//  DiaryEntry.swift
//  VibeNotchMulti
//
//  Daily diary entry model, mood presets, and pure local-calendar date/streak utilities.
//

import Foundation
import SwiftUI

enum DiaryMood: String, Codable, CaseIterable, Identifiable, Sendable {
    case happy
    case calm
    case fulfilled
    case inspired
    case tired
    case low

    var id: String { rawValue }

    var emoji: String {
        switch self {
        case .happy: return "😊"
        case .calm: return "😌"
        case .fulfilled: return "🔥"
        case .inspired: return "💡"
        case .tired: return "😮‍💨"
        case .low: return "🌧"
        }
    }

    var label: String {
        switch self {
        case .happy: return "开心"
        case .calm: return "平静"
        case .fulfilled: return "充实"
        case .inspired: return "灵感"
        case .tired: return "疲惫"
        case .low: return "低落"
        }
    }

    var tintColor: Color {
        switch self {
        case .happy: return TerminalColors.amber
        case .calm: return TerminalColors.cyan
        case .fulfilled: return TerminalColors.green
        case .inspired: return Color(red: 0.96, green: 0.78, blue: 0.28)
        case .tired: return TerminalColors.magenta
        case .low: return TerminalColors.blue
        }
    }
}

struct DiaryEntry: Codable, Identifiable, Equatable, Sendable {
    /// Canonical local date key `"yyyy-MM-dd"` (one primary entry per day)
    let dateKey: String
    var title: String
    var content: String
    var mood: DiaryMood?
    var tags: [String]
    let createdAt: Date
    var updatedAt: Date

    var id: String { dateKey }

    enum CodingKeys: String, CodingKey {
        case dateKey, title, content, mood, tags, createdAt, updatedAt
    }

    init(
        dateKey: String,
        title: String = "",
        content: String = "",
        mood: DiaryMood? = nil,
        tags: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.dateKey = dateKey
        self.title = title
        self.content = content
        self.mood = mood
        self.tags = tags
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dateKey = try c.decode(String.self, forKey: .dateKey)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.mood = try c.decodeIfPresent(DiaryMood.self, forKey: .mood)
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        let now = Date()
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.createdAt
    }

    var isMeaningfullyEmpty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && mood == nil
            && tags.isEmpty
    }

    /// Count of non-whitespace characters across title & body (matches Chinese/mixed diary intuition)
    var characterCount: Int {
        let titleCount = title.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        let bodyCount = content.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
        return titleCount + bodyCount
    }

    /// Compact single-paragraph preview snippet for archive cards
    var previewSnippet: String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lines = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: " · ")
    }

    /// Formats the entry as clean Markdown for copy/export
    func formattedMarkdown(calendar: Calendar = .current) -> String {
        var lines: [String] = []
        let headingDate = DiaryDateHelper.fullChineseDateAndWeekday(for: dateKey, calendar: calendar)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty {
            lines.append("# \(headingDate)")
        } else {
            lines.append("# \(headingDate) · \(cleanTitle)")
        }

        var metaParts: [String] = []
        if let mood {
            metaParts.append("心情：\(mood.emoji) \(mood.label)")
        }
        if !tags.isEmpty {
            metaParts.append("标签：" + tags.map { "#\($0)" }.joined(separator: " "))
        }
        if !metaParts.isEmpty {
            lines.append("")
            lines.append("> " + metaParts.joined(separator: " | "))
        }

        let body = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            lines.append("")
            lines.append(body)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Calendar & Streak Helpers

struct DiaryCalendarDayCell: Identifiable, Equatable {
    let id: String
    let dateKey: String?
    let dayNumber: Int?
}

enum DiaryDateHelper {
    /// Converts a Date into canonical local `"yyyy-MM-dd"` key
    static func dateKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Parses canonical `"yyyy-MM-dd"` back to local noon Date (avoids DST midnight drift)
    static func date(from dateKey: String, calendar: Calendar = .current) -> Date? {
        let parts = dateKey.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]),
              (1...12).contains(m),
              (1...31).contains(d) else {
            return nil
        }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        guard let resolved = calendar.date(from: comps) else { return nil }
        // Guard invalid calendar dates like 2026-02-31
        return dateKey == Self.dateKey(for: resolved, calendar: calendar) ? resolved : nil
    }

    static func monthKey(for dateKey: String) -> String {
        guard dateKey.count >= 7 else { return dateKey }
        return String(dateKey.prefix(7))
    }

    static func addingDays(_ delta: Int, to dateKey: String, calendar: Calendar = .current) -> String? {
        guard let base = date(from: dateKey, calendar: calendar),
              let shifted = calendar.date(byAdding: .day, value: delta, to: base) else {
            return nil
        }
        return Self.dateKey(for: shifted, calendar: calendar)
    }

    static func addingMonths(_ delta: Int, to monthKey: String, calendar: Calendar = .current) -> String? {
        guard let base = date(from: "\(monthKey)-01", calendar: calendar),
              let shifted = calendar.date(byAdding: .month, value: delta, to: base) else {
            return nil
        }
        return Self.monthKey(for: Self.dateKey(for: shifted, calendar: calendar))
    }

    static func chineseWeekdayShort(for date: Date, calendar: Calendar = .current) -> String {
        // Calendar weekday: 1 = Sunday ... 7 = Saturday
        switch calendar.component(.weekday, from: date) {
        case 1: return "周日"
        case 2: return "周一"
        case 3: return "周二"
        case 4: return "周三"
        case 5: return "周四"
        case 6: return "周五"
        case 7: return "周六"
        default: return ""
        }
    }

    static func fullChineseDateAndWeekday(for dateKey: String, calendar: Calendar = .current) -> String {
        guard let d = date(from: dateKey, calendar: calendar) else { return dateKey }
        let comps = calendar.dateComponents([.year, .month, .day], from: d)
        let y = comps.year ?? 0
        let m = comps.month ?? 0
        let day = comps.day ?? 0
        let wd = chineseWeekdayShort(for: d, calendar: calendar)
        return "\(y)年\(m)月\(day)日 · \(wd)"
    }

    static func monthChineseLabel(for monthKey: String, calendar: Calendar = .current) -> String {
        guard let d = date(from: "\(monthKey)-01", calendar: calendar) else { return monthKey }
        let comps = calendar.dateComponents([.year, .month], from: d)
        return "\(comps.year ?? 0)年\(comps.month ?? 0)月"
    }

    static func dayNumber(for dateKey: String) -> String {
        let parts = dateKey.split(separator: "-")
        guard parts.count == 3, let day = Int(parts[2]) else { return dateKey }
        return String(format: "%02d", day)
    }

    static func relativeBadge(for dateKey: String, todayKey: String, calendar: Calendar = .current) -> String? {
        if dateKey == todayKey { return "今天" }
        if let yesterday = addingDays(-1, to: todayKey, calendar: calendar), dateKey == yesterday {
            return "昨天"
        }
        if let dayBefore = addingDays(-2, to: todayKey, calendar: calendar), dateKey == dayBefore {
            return "前天"
        }
        return nil
    }

    /// Generates Monday-first 7-column calendar cells for the given `"yyyy-MM"` month key.
    static func monthGridCells(for monthKey: String, calendar: Calendar = .current) -> [DiaryCalendarDayCell] {
        guard let firstDay = date(from: "\(monthKey)-01", calendar: calendar),
              let range = calendar.range(of: .day, in: .month, for: firstDay) else {
            return []
        }

        // Convert Sunday=1...Saturday=7 to Monday=0...Sunday=6
        let firstWeekday = calendar.component(.weekday, from: firstDay)
        let leadingBlanks = (firstWeekday + 5) % 7

        var cells: [DiaryCalendarDayCell] = []
        cells.reserveCapacity(leadingBlanks + range.count + 6)

        for i in 0..<leadingBlanks {
            cells.append(DiaryCalendarDayCell(id: "\(monthKey)-lead-\(i)", dateKey: nil, dayNumber: nil))
        }

        for day in range {
            let key = String(format: "%@-%02d", monthKey, day)
            cells.append(DiaryCalendarDayCell(id: key, dateKey: key, dayNumber: day))
        }

        let remainder = cells.count % 7
        if remainder != 0 {
            for i in 0..<(7 - remainder) {
                cells.append(DiaryCalendarDayCell(id: "\(monthKey)-trail-\(i)", dateKey: nil, dayNumber: nil))
            }
        }
        return cells
    }

    /// Computes active consecutive writing streak in days.
    /// Counts backwards from `todayKey` if written today, otherwise allows grace period starting from yesterday.
    static func currentStreak(writtenDateKeys: Set<String>, todayKey: String, calendar: Calendar = .current) -> Int {
        guard !writtenDateKeys.isEmpty else { return 0 }

        var cursor: String
        if writtenDateKeys.contains(todayKey) {
            cursor = todayKey
        } else if let yesterday = addingDays(-1, to: todayKey, calendar: calendar),
                  writtenDateKeys.contains(yesterday) {
            cursor = yesterday
        } else {
            return 0
        }

        var streak = 0
        while writtenDateKeys.contains(cursor) {
            streak += 1
            guard let prev = addingDays(-1, to: cursor, calendar: calendar) else { break }
            cursor = prev
        }
        return streak
    }

    static func shortTimeString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
