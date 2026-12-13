import Foundation

public enum TimestampParser {
    private static let withFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let withoutFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    public static func parseISO8601(_ value: String) -> Date? {
        if let date = try? withFractional.parse(value) {
            return date
        }
        return try? withoutFractional.parse(value)
    }
}
