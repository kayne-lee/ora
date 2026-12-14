import CryptoKit
import Foundation

// Live probe (2026-12-13, Claude Code 2.1.346):
// - Keychain "Claude Code-credentials" holds JSON; `claudeAiOauth` has accessToken, refreshToken,
//   expiresAt (Int, epoch ms), refreshTokenExpiresAt, scopes, subscriptionType (e.g. "pro"),
//   rateLimitTier, accountUuid, organizationUuid. The same item also carries `mcpOAuth` entries.
// - GET https://api.anthropic.com/api/oauth/usage (Bearer + `anthropic-beta: oauth-2025-04-20`) -> 200.
//   `five_hour` / `seven_day` are objects with `utilization` (Double, percent used) and `resets_at`
//   (ISO-8601 String); `seven_day_opus` / `seven_day_sonnet` are null or the same shape; many other
//   keys (extra_usage, spend, limits, ...) are ignored.
// - Non-default CLAUDE_CONFIG_DIR service name: NOT confirmed live (only the default item exists in this
//   Keychain, and the installed binary doesn't expose the string). Best evidence from Claude Code's
//   source: "Claude Code-credentials-" + first 8 hex chars of sha256(CLAUDE_CONFIG_DIR). See keychainService.

public struct ClaudeUsageProvider: AccountUsageProvider {
    public let service = AccountService.claude

    private static let signInHint = "Run claude to sign in again"
    private static let defaultService = "Claude Code-credentials"
    private static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private let http: HTTPClient
    private let readKeychain: @Sendable (String) -> Data?
    private let homeDirectory: URL

    public init(
        http: HTTPClient = URLSession.shared,
        readKeychain: @Sendable @escaping (String) -> Data? = KeychainReader.genericPassword,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.http = http
        self.readKeychain = readKeychain
        self.homeDirectory = homeDirectory
    }

    /// Keychain service Claude Code uses for a config folder (nil = default `~/.claude`).
    static func keychainService(configDirectory: String?) -> String {
        guard let configDirectory else { return defaultService }
        let hash = SHA256.hash(data: Data(configDirectory.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(defaultService)-\(hash)"
    }

    public func discover(configDirectory: String?) async -> DiscoveredLogin? {
        guard let credentials = credentials(configDirectory: configDirectory) else { return nil }
        return DiscoveredLogin(email: email(configDirectory: configDirectory), plan: credentials.plan)
    }

    public func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        func result(
            _ status: AccountStatus, email: String? = nil, plan: String? = nil, windows: [RateLimitWindow] = []
        ) -> AccountUsage {
            AccountUsage(account: account, email: email, plan: plan, windows: windows, status: status, fetchedAt: now)
        }
        let signInAgain = AccountStatus.signInAgain(hint: Self.signInHint)

        guard let credentials = credentials(configDirectory: account.configDirectory),
              credentials.expiresAt > now
        else { return result(signInAgain) }
        let email = email(configDirectory: account.configDirectory)

        var request = URLRequest(url: Self.usageURL, timeoutInterval: 20)
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")

        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await http.send(request) } catch {
            return result(.unavailable("Network error"), email: email, plan: credentials.plan)
        }
        switch response.statusCode {
        case 200: break
        case 401: return result(signInAgain, email: email, plan: credentials.plan)
        case 429: return result(.rateLimited, email: email, plan: credentials.plan)
        default: return result(.unavailable("HTTP \(response.statusCode)"), email: email, plan: credentials.plan)
        }

        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return result(.unavailable("Unexpected response"), email: email, plan: credentials.plan)
        }
        let windows = [
            ("five_hour", "5-hour", 300),
            ("seven_day", "Weekly", 10080),
            ("seven_day_opus", "Weekly (Opus)", 10080),
            ("seven_day_sonnet", "Weekly (Sonnet)", 10080),
        ].compactMap { key, label, minutes -> RateLimitWindow? in
            guard let entry = root[key] as? [String: Any], let used = entry["utilization"] as? Double else { return nil }
            return RateLimitWindow(
                id: key, label: label, usedPercent: used, windowMinutes: minutes,
                resetsAt: (entry["resets_at"] as? String).flatMap(Self.parseDate)
            )
        }
        guard !windows.isEmpty else {
            return result(.unavailable("Unexpected response"), email: email, plan: credentials.plan)
        }
        return result(.ok, email: email, plan: credentials.plan, windows: windows)
    }

    // MARK: - Credentials

    private struct Credentials {
        var accessToken: String
        var expiresAt: Date
        var plan: String?
    }

    private func credentials(configDirectory: String?) -> Credentials? {
        guard let data = readKeychain(Self.keychainService(configDirectory: configDirectory)),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String,
              let expiresMs = (oauth["expiresAt"] as? NSNumber)?.doubleValue
        else { return nil }
        return Credentials(
            accessToken: token,
            expiresAt: Date(timeIntervalSince1970: expiresMs / 1000),
            plan: (oauth["subscriptionType"] as? String).flatMap { $0.isEmpty ? nil : $0.capitalized }
        )
    }

    /// `~/.claude.json` for the default login, `<folder>/.claude.json` for a custom folder.
    private func email(configDirectory: String?) -> String? {
        let file = configDirectory.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }?
            .appendingPathComponent(".claude.json") ?? homeDirectory.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: file),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let account = root["oauthAccount"] as? [String: Any]
        else { return nil }
        return account["emailAddress"] as? String
    }

    private static func parseDate(_ string: String) -> Date? {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return plain.date(from: string) ?? fractional.date(from: string)
    }
}
