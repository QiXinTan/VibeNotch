import Foundation
import Testing
@testable import VibeNotch

@Suite("ReminderDateFormatter Quick Parsing & Labels")
struct ReminderDateFormatterTests {
    private func makeLocalDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return Calendar.current.date(from: comps)!
    }

    @Test("Parses relative minutes and hours in English and Chinese")
    func parseRelativeMinutesAndHours() {
        let now = makeLocalDate(year: 2026, month: 5, day: 10, hour: 14, minute: 0)

        #expect(ReminderDateFormatter.parseQuickInput("10m", now: now)?.timeIntervalSince(now) == 600)
        #expect(ReminderDateFormatter.parseQuickInput("15min", now: now)?.timeIntervalSince(now) == 900)
        #expect(ReminderDateFormatter.parseQuickInput("30分", now: now)?.timeIntervalSince(now) == 1800)
        #expect(ReminderDateFormatter.parseQuickInput("45分钟", now: now)?.timeIntervalSince(now) == 2700)
        #expect(ReminderDateFormatter.parseQuickInput("1.5h", now: now)?.timeIntervalSince(now) == 5400)
        #expect(ReminderDateFormatter.parseQuickInput("2小时", now: now)?.timeIntervalSince(now) == 7200)
        #expect(ReminderDateFormatter.parseQuickInput("0.5时", now: now)?.timeIntervalSince(now) == 1800)
    }

    @Test("Parses clock times, full-width colons, past rollover, and tomorrow prefixes")
    func parseClockTimesRolloverAndTomorrow() {
        let now = makeLocalDate(year: 2026, month: 5, day: 10, hour: 14, minute: 0)
        let cal = Calendar.current

        let todayAfternoon = ReminderDateFormatter.parseQuickInput("16:30", now: now)
        let todayFullWidth = ReminderDateFormatter.parseQuickInput("16：30", now: now)
        #expect(todayAfternoon == makeLocalDate(year: 2026, month: 5, day: 10, hour: 16, minute: 30))
        #expect(todayFullWidth == todayAfternoon)

        let rollover = ReminderDateFormatter.parseQuickInput("09:00", now: now)
        #expect(rollover == makeLocalDate(year: 2026, month: 5, day: 11, hour: 9, minute: 0))

        let tomorrowCN = ReminderDateFormatter.parseQuickInput("明天 18:15", now: now)
        let tomorrowEN = ReminderDateFormatter.parseQuickInput("tomorrow 18:15", now: now)
        let expectedTomorrow = cal.date(byAdding: .day, value: 1, to: makeLocalDate(year: 2026, month: 5, day: 10, hour: 18, minute: 15))
        #expect(tomorrowCN == expectedTomorrow)
        #expect(tomorrowEN == expectedTomorrow)
    }

    @Test("Rejects malformed or out-of-range inputs")
    func rejectsInvalidInputs() {
        let now = makeLocalDate(year: 2026, month: 5, day: 10, hour: 14, minute: 0)
        let invalid = ["", "   ", "0m", "-5m", "0h", "25:00", "12:60", "abc", "明天", "14:"]
        for input in invalid {
            #expect(ReminderDateFormatter.parseQuickInput(input, now: now) == nil)
        }
    }

    @Test("Formats due and sub-hour short labels accurately")
    func shortLabelDueAndMinutes() {
        let now = makeLocalDate(year: 2026, month: 5, day: 10, hour: 14, minute: 0)
        #expect(ReminderDateFormatter.shortLabel(for: now, now: now) == "已到点")
        #expect(ReminderDateFormatter.shortLabel(for: now.addingTimeInterval(-30), now: now) == "已到点")
        #expect(ReminderDateFormatter.shortLabel(for: now.addingTimeInterval(15 * 60), now: now) == "15m")
    }
}
