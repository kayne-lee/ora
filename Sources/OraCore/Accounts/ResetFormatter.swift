import Foundation

/// Short "resets in" text: `45m`, `1h 20m` under a day, weekday under six days, else `Dec 22`.
public enum ResetFormatter {
    public static func text(resetsAt: Date?, now: Date, calendar: Calendar) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        let interval = resetsAt.timeIntervalSince(now)

        if interval < 86_400 {
            let minutes = Int((interval / 60).rounded(.up))
            let hours = minutes / 60
            return hours > 0 ? String(format: "%dh %02dm", hours, minutes % 60) : "\(minutes)m"
        }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        // Past six days the weekday can match today's (e.g. 6.5 days from Sunday evening is Sunday), so show the date.
        formatter.setLocalizedDateFormatFromTemplate(interval < 6 * 86_400 ? "EEE" : "MMMd")
        return formatter.string(from: resetsAt)
    }

    /// Clock time for a moment within a day (`3:40 PM`), else its weekday (`Tue`).
    public static func clockText(at date: Date, now: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        formatter.setLocalizedDateFormatFromTemplate(date.timeIntervalSince(now) < 86_400 ? "jmm" : "EEE")
        return formatter.string(from: date)
    }
}
