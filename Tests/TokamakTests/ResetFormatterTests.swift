import Foundation
import Testing
@testable import TokamakCore

@Suite("ResetFormatter")
struct ResetFormatterTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    // 2026-12-13 18:00 UTC (a Sunday)
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 18))!
    }

    private func text(_ offset: TimeInterval) -> String? {
        ResetFormatter.text(resetsAt: now.addingTimeInterval(offset), now: now, calendar: calendar)
    }

    @Test func hoursAndMinutes() {
        #expect(text(80 * 60) == "1h 20m")
    }

    @Test func minutesOnly() {
        #expect(text(45 * 60) == "45m")
    }

    @Test func weekdayWhenOverADay() {
        #expect(text(30 * 3600) == "Tue")
    }

    @Test func monthDayWhenOverAWeek() {
        #expect(text(9 * 86400) == "Dec 22")
        // 6.5 days out lands on the same weekday as today, so a weekday would be ambiguous.
        #expect(text(6.5 * 86400) == "Dec 20")
    }

    @Test func pastIsNil() {
        #expect(text(-60) == nil)
    }

    @Test func nilIsNil() {
        #expect(ResetFormatter.text(resetsAt: nil, now: now, calendar: calendar) == nil)
    }

    @Test func clockTimeWithinADay() {
        #expect(ResetFormatter.clockText(at: now.addingTimeInterval(100 * 60), now: now, calendar: calendar) == "7:40\u{202F}PM") // macOS puts a narrow no-break space before AM/PM
    }

    @Test func weekdayPastADay() {
        #expect(ResetFormatter.clockText(at: now.addingTimeInterval(2 * 86_400), now: now, calendar: calendar) == "Tue")
    }
}
