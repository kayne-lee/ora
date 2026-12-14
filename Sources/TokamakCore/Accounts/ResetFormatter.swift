import Foundation

/// Short "resets in" text: `45m`, `1h 20m` under a day, weekday under a week, else `Dec 22`.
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
        // A weekday is unambiguous only within the coming week.
        formatter.setLocalizedDateFormatFromTemplate(interval < 7 * 86_400 ? "EEE" : "MMMd")
        return formatter.string(from: resetsAt)
    }
}
