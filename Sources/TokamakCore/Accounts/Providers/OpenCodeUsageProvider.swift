import Foundation
import SQLite3

// Reads the OAuth token OpenCode already saved in <data>/opencode.db (read-only) and calls the
// official Go usage endpoint: GET https://opencode.ai/zen/go/v1/usage
// -> {"usage":{"rolling":{"percent":12,"resetsAt":"..."},"weekly":{...},"monthly":{...}}}
// The token is read-only; Tokamak never refreshes or writes it.
public struct OpenCodeUsageProvider: AccountUsageProvider {
    public let service = AccountService.opencode

    private let http: HTTPClient
    private let baseURL: URL
    private let accessToken: @Sendable (String?) -> String?

    public init(
        http: HTTPClient = URLSession.shared,
        baseURL: URL = URL(string: "https://opencode.ai/zen/go/v1/usage")!,
        accessToken: @escaping @Sendable (String?) -> String? = OpenCodeUsageProvider.readAccessToken
    ) {
        self.http = http
        self.baseURL = baseURL
        self.accessToken = accessToken
    }

    /// A saved login is enough to add the account; the first fetch reports network or sign-in problems.
    public func discover(configDirectory: String?) async -> DiscoveredLogin? {
        accessToken(configDirectory) == nil ? nil : DiscoveredLogin()
    }

    public func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        func result(_ status: AccountStatus, _ windows: [RateLimitWindow] = []) -> AccountUsage {
            AccountUsage(account: account, windows: windows, status: status, fetchedAt: now)
        }
        guard let token = accessToken(account.configDirectory) else {
            return result(.signInAgain(hint: "Run opencode to sign in"))
        }
        var request = URLRequest(url: baseURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let output: (Data, HTTPURLResponse)
        do { output = try await http.send(request) } catch {
            return result(.unavailable("Couldn't reach OpenCode. Check your connection."))
        }
        switch output.1.statusCode {
        case 200: break
        case 401, 403: return result(.signInAgain(hint: "Run opencode to sign in"))
        case 429: return result(.rateLimited)
        default: return result(.unavailable("OpenCode usage failed"))
        }
        guard let json = try? JSONSerialization.jsonObject(with: output.0) as? [String: Any],
              let usage = json["usage"] as? [String: Any]
        else { return result(.unavailable("Unexpected response")) }

        let specs: [(String, String, Int)] = [
            ("rolling", "5-hour", 300),
            ("weekly", "Weekly", 10080),
            ("monthly", "Monthly", 43200),
        ]
        let windows = specs.compactMap { key, label, minutes -> RateLimitWindow? in
            guard let window = usage[key] as? [String: Any],
                  let percent = (window["percent"] as? NSNumber)?.doubleValue
            else { return nil }
            return RateLimitWindow(
                id: key, label: label, usedPercent: percent, windowMinutes: minutes,
                resetsAt: Self.parseDate(window["resetsAt"] as? String))
        }
        return windows.isEmpty ? result(.unavailable("Unexpected response")) : result(.ok, windows)
    }

    public static func databaseURL(for configDirectory: String?) -> URL {
        let directory = configDirectory.map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        } ?? AccountService.opencode.defaultConfigDirectory!
        return directory.appendingPathComponent("opencode.db", isDirectory: false)
    }

    public static func readAccessToken(configDirectory: String?) -> String? {
        let dbURL = databaseURL(for: configDirectory)
        let token = ReadOnlySQLite.withConnection(to: dbURL) { db -> String? in
            let sql = """
            SELECT json_extract(value, '$.access') FROM credential
            WHERE integration_id = 'opencode' AND active = 1
            ORDER BY time_updated DESC LIMIT 1
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
            let value = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        return token ?? nil
    }

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(raw, strategy: Date.ISO8601FormatStyle()))
    }
}
