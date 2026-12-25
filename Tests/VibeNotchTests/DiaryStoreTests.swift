import Foundation
import Testing
@testable import VibeNotch

@Suite("DiaryStore & DiaryDateHelper Persistence, Calendar, Search & Recovery")
@MainActor
struct DiaryStoreTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibenotch-diary-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try body(tempDir)
    }

    private func fixedCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        return cal
    }

    @Test("DiaryDateHelper parses valid dates, rejects invalid calendar dates, and computes offsets")
    func dateHelperParsingAndOffsets() throws {
        let cal = fixedCalendar()

        let dec24 = try #require(DiaryDateHelper.date(from: "2026-12-24", calendar: cal))
        #expect(DiaryDateHelper.dateKey(for: dec24, calendar: cal) == "2026-12-24")
        #expect(DiaryDateHelper.fullChineseDateAndWeekday(for: "2026-12-24", calendar: cal) == "2026年12月24日 · 周四")
        #expect(DiaryDateHelper.monthKey(for: "2026-12-24") == "2026-12")
        #expect(DiaryDateHelper.monthChineseLabel(for: "2026-12", calendar: cal) == "2026年12月")

        // Reject invalid calendar dates
        #expect(DiaryDateHelper.date(from: "2026-02-30", calendar: cal) == nil)
        #expect(DiaryDateHelper.date(from: "2026-13-01", calendar: cal) == nil)
        #expect(DiaryDateHelper.date(from: "not-a-date", calendar: cal) == nil)

        // Day & month offsets across year boundary
        #expect(DiaryDateHelper.addingDays(1, to: "2026-12-31", calendar: cal) == "2027-01-01")
        #expect(DiaryDateHelper.addingDays(-1, to: "2026-01-01", calendar: cal) == "2025-12-31")
        #expect(DiaryDateHelper.addingMonths(1, to: "2026-12", calendar: cal) == "2027-01")
        #expect(DiaryDateHelper.addingMonths(-1, to: "2026-01", calendar: cal) == "2025-12")

        // Relative badges
        #expect(DiaryDateHelper.relativeBadge(for: "2026-12-24", todayKey: "2026-12-24", calendar: cal) == "今天")
        #expect(DiaryDateHelper.relativeBadge(for: "2026-12-23", todayKey: "2026-12-24", calendar: cal) == "昨天")
        #expect(DiaryDateHelper.relativeBadge(for: "2026-12-22", todayKey: "2026-12-24", calendar: cal) == "前天")
        #expect(DiaryDateHelper.relativeBadge(for: "2026-12-20", todayKey: "2026-12-24", calendar: cal) == nil)
    }

    @Test("Month grid builds Monday-first 7-column calendar cells including leap years")
    func monthGridLayoutAndLeapYear() {
        let cal = fixedCalendar()

        // 2026-12-01 is Tuesday -> 1 leading blank (Mon), 31 days
        let dec2026 = DiaryDateHelper.monthGridCells(for: "2026-12", calendar: cal)
        #expect(dec2026.count % 7 == 0)
        #expect(dec2026[0].dayNumber == nil)
        #expect(dec2026[1].dayNumber == 1)
        #expect(dec2026[1].dateKey == "2026-12-01")
        let nonNilDays = dec2026.compactMap(\.dayNumber)
        #expect(nonNilDays.count == 31)
        #expect(nonNilDays.last == 31)

        // Leap year 2024-02 has 29 days
        let feb2024 = DiaryDateHelper.monthGridCells(for: "2024-02", calendar: cal)
        #expect(feb2024.count % 7 == 0)
        #expect(feb2024.compactMap(\.dayNumber).count == 29)
    }

    @Test("Streak computation handles active today, yesterday grace period, and gaps")
    func streakComputation() {
        let cal = fixedCalendar()

        #expect(DiaryDateHelper.currentStreak(writtenDateKeys: [], todayKey: "2026-12-24", calendar: cal) == 0)

        // Written today + 2 prior consecutive days -> 3
        let activeSet: Set<String> = ["2026-12-24", "2026-12-23", "2026-12-22", "2026-12-20"]
        #expect(DiaryDateHelper.currentStreak(writtenDateKeys: activeSet, todayKey: "2026-12-24", calendar: cal) == 3)

        // Not written today yet, but wrote yesterday & day before -> 2 (grace period)
        let graceSet: Set<String> = ["2026-12-23", "2026-12-22"]
        #expect(DiaryDateHelper.currentStreak(writtenDateKeys: graceSet, todayKey: "2026-12-24", calendar: cal) == 2)

        // Last entry was 2 days ago -> streak broken (0)
        let brokenSet: Set<String> = ["2026-12-22", "2026-12-21"]
        #expect(DiaryDateHelper.currentStreak(writtenDateKeys: brokenSet, todayKey: "2026-12-24", calendar: cal) == 0)
    }

    @Test("DiaryStore CRUD, tag normalization, empty auto-pruning, and adjacent navigation")
    func crudTagsPruningAndNavigation() throws {
        try withTempDir { tempDir in
            let store = DiaryStore(storageDirectory: tempDir)
            #expect(store.totalEntriesCount == 0)

            store.updateContent(for: "2026-12-24", title: "平安夜复盘", content: "完成了日记功能设计。", immediate: true)
            store.toggleMood(for: "2026-12-24", mood: .fulfilled)
            #expect(store.addTag(for: "2026-12-24", rawTag: " #开发 "))
            #expect(!store.addTag(for: "2026-12-24", rawTag: "开发")) // case-insensitive dedup
            #expect(!store.addTag(for: "2026-12-24", rawTag: "   "))

            let entry = try #require(store.entry(for: "2026-12-24"))
            #expect(entry.title == "平安夜复盘")
            #expect(entry.mood == .fulfilled)
            #expect(entry.tags == ["开发"])
            #expect(entry.characterCount == 15)

            // Append content adds clean paragraph separation
            store.appendContent(for: "2026-12-24", snippet: "晚间散步很放松。")
            #expect(store.entry(for: "2026-12-24")?.content == "完成了日记功能设计。\n\n晚间散步很放松。")

            // Add an older entry to verify adjacent navigation
            store.updateContent(for: "2026-12-20", content: "周末整理书桌", immediate: true)
            #expect(store.adjacentWrittenDateKey(from: "2026-12-24", older: true) == "2026-12-20")
            #expect(store.adjacentWrittenDateKey(from: "2026-12-20", older: false) == "2026-12-24")
            #expect(store.adjacentWrittenDateKey(from: "2026-12-20", older: true) == nil)

            // Clearing all fields auto-prunes the empty record so no ghost entry remains
            store.updateContent(for: "2026-12-24", title: "   ", content: "\n\t ", immediate: true)
            #expect(store.hasEntry(for: "2026-12-24")) // still has mood & tag
            store.toggleMood(for: "2026-12-24", mood: .fulfilled) // toggles off
            store.removeTag(for: "2026-12-24", tag: "开发")
            #expect(!store.hasEntry(for: "2026-12-24"))
            #expect(store.entry(for: "2026-12-24") == nil)
            #expect(store.totalEntriesCount == 1)
        }
    }

    @Test("Search, mood filtering, month grouping, delete undo, and Markdown export")
    func searchGroupingDeleteUndoAndMarkdown() throws {
        try withTempDir { tempDir in
            let cal = fixedCalendar()
            let store = DiaryStore(storageDirectory: tempDir)

            store.updateContent(for: "2026-12-24", title: "圣诞前夜", content: "写代码与喝热可可", immediate: true)
            store.toggleMood(for: "2026-12-24", mood: .happy)
            _ = store.addTag(for: "2026-12-24", rawTag: "生活")

            store.updateContent(for: "2026-11-15", title: "模型实验", content: "整理评测指标", immediate: true)
            store.toggleMood(for: "2026-11-15", mood: .inspired)
            _ = store.addTag(for: "2026-11-15", rawTag: "工作")

            #expect(store.searchEntries(query: "热可可").map(\.dateKey) == ["2026-12-24"])
            #expect(store.searchEntries(query: "工作").map(\.dateKey) == ["2026-11-15"])
            #expect(store.searchEntries(query: "2026-11").map(\.dateKey) == ["2026-11-15"])
            #expect(store.searchEntries(query: "", moodFilter: .happy).map(\.dateKey) == ["2026-12-24"])

            let groups = store.groupedEntries(calendar: cal)
            #expect(groups.map(\.monthKey) == ["2026-12", "2026-11"])
            #expect(groups[0].displayTitle == "2026年12月")

            let md = store.exportAllAsMarkdown(calendar: cal)
            #expect(md.contains("# 2026年12月24日 · 周四 · 圣诞前夜"))
            #expect(md.contains("心情：😊 开心"))
            #expect(md.contains("#生活"))
            #expect(md.contains("写代码与喝热可可"))

            // Delete & undo restore
            store.deleteEntry(for: "2026-12-24")
            #expect(!store.hasEntry(for: "2026-12-24"))
            #expect(store.canUndoDelete)
            let restored = try #require(store.undoLastDelete())
            #expect(restored.dateKey == "2026-12-24")
            #expect(store.entry(for: "2026-12-24")?.title == "圣诞前夜")
            #expect(!store.canUndoDelete)
        }
    }

    @Test("Persistence round-trip, rolling .bak backup, and corrupt-file auto-recovery")
    func persistenceRoundTripAndCorruptRecovery() throws {
        try withTempDir { tempDir in
            let store = DiaryStore(storageDirectory: tempDir)
            store.updateContent(for: "2026-12-24", title: "第一版", content: "今天非常充实。")
            store.flushSync()

            let reloaded = DiaryStore(storageDirectory: tempDir)
            #expect(reloaded.totalEntriesCount == 1)
            #expect(reloaded.entry(for: "2026-12-24")?.title == "第一版")
            #expect(reloaded.entry(for: "2026-12-24")?.content == "今天非常充实。")

            // Second write triggers rolling diary.json.bak
            reloaded.updateContent(for: "2026-12-24", title: "第二版", immediate: true)
            reloaded.flushSync()

            let primaryURL = tempDir.appendingPathComponent("diary.json")
            let bakURL = tempDir.appendingPathComponent("diary.json.bak")
            #expect(FileManager.default.fileExists(atPath: primaryURL.path))
            #expect(FileManager.default.fileExists(atPath: bakURL.path))

            // Corrupt primary diary.json -> verify quarantine copy & automatic recovery from .bak
            try Data("{broken diary json".utf8).write(to: primaryURL, options: .atomic)
            let recovered = DiaryStore(storageDirectory: tempDir)
            #expect(recovered.totalEntriesCount == 1)
            #expect(recovered.entry(for: "2026-12-24")?.title == "第一版")
            #expect(recovered.entry(for: "2026-12-24")?.content == "今天非常充实。")

            let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            #expect(files.contains(where: { $0.hasPrefix("diary.json.corrupt-") }))
        }
    }
}
