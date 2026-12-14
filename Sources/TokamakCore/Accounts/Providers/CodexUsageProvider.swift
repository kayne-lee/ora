import Foundation

/// Reads Codex "usage left" from the ChatGPT usage endpoint using the CLI's own token (read-only, never refreshed),
/// falling back to the newest rate limits in local rollout logs when the network call fails.
public struct CodexUsageProvider: AccountUsageProvider {
    public let service = AccountService.codex

    private static let signIn = AccountStatus.signInAgain(hint: "Run codex login")
    private static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    private let http: HTTPClient
    private let homeDirectory: URL

    public init(
        http: HTTPClient = URLSession.shared,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.http = http
        self.homeDirectory = homeDirectory
    }

    private struct Auth {
        var accessToken: String
        var accountID: String?
        var email: String?
    }

    private struct Response: Decodable {
        struct Window: Decodable {
            var usedPercent: Double
            var limitWindowSeconds: Int
            var resetAt: Double?
            enum CodingKeys: String, CodingKey {
                case usedPercent = "used_percent", limitWindowSeconds = "limit_window_seconds", resetAt = "reset_at"
            }
        }
        struct RateLimit: Decodable {
            var primaryWindow: Window?
            var secondaryWindow: Window?
            enum CodingKeys: String, CodingKey { case primaryWindow = "primary_window", secondaryWindow = "secondary_window" }
        }
        var planType: String?
        var rateLimit: RateLimit?
        enum CodingKeys: String, CodingKey { case planType = "plan_type", rateLimit = "rate_limit" }
    }

    private func directory(_ configDirectory: String?) -> URL {
        configDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? homeDirectory.appendingPathComponent(".codex", isDirectory: true)
    }

    // Re-read on every call; the token is only ever sent to chatgpt.com.
    private func readAuth(_ dir: URL) -> Auth? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("auth.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String, !access.isEmpty
        else { return nil }
        return Auth(
            accessToken: access,
            accountID: tokens["account_id"] as? String,
            email: (tokens["id_token"] as? String).flatMap(Self.email(fromJWT:))
        )
    }

    // Unverified decode: the token is only mined for a display label.
    private static func email(fromJWT jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["email"] as? String
    }

    private static func label(seconds: Int) -> String {
        switch seconds {
        case 18_000: return "5-hour"
        case 604_800: return "Weekly"
        case let s where s >= 86_400 && s % 86_400 == 0: return "\(s / 86_400)-day"
        default: return "\(seconds / 3600)-hour"
        }
    }

    private static func window(_ id: String, _ w: Response.Window?) -> RateLimitWindow? {
        w.map {
            RateLimitWindow(
                id: id,
                label: label(seconds: $0.limitWindowSeconds),
                usedPercent: $0.usedPercent,
                windowMinutes: $0.limitWindowSeconds / 60,
                resetsAt: $0.resetAt.map { Date(timeIntervalSince1970: $0) }
            )
        }
    }

    public func discover(configDirectory: String?) async -> DiscoveredLogin? {
        readAuth(directory(configDirectory)).map { DiscoveredLogin(email: $0.email, plan: nil) }
    }

    public func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        let dir = directory(account.configDirectory)
        func result(_ status: AccountStatus, email: String? = nil, plan: String? = nil, windows: [RateLimitWindow] = []) -> AccountUsage {
            AccountUsage(account: account, email: email, plan: plan, windows: windows, status: status, fetchedAt: now)
        }
        guard let auth = readAuth(dir) else { return result(Self.signIn) }

        var request = URLRequest(url: Self.usageURL, timeoutInterval: 20)
        request.setValue("Bearer \(auth.accessToken)", forHTTPHeaderField: "Authorization")
        if let id = auth.accountID { request.setValue(id, forHTTPHeaderField: "ChatGPT-Account-Id") }

        do {
            let (data, response) = try await http.send(request)
            switch response.statusCode {
            case 401, 403: return result(Self.signIn, email: auth.email)
            case 429: return result(.rateLimited, email: auth.email)
            case 200..<300:
                let decoded = try JSONDecoder().decode(Response.self, from: data)
                let windows = [Self.window("primary", decoded.rateLimit?.primaryWindow),
                               Self.window("secondary", decoded.rateLimit?.secondaryWindow)].compactMap { $0 }
                return result(.ok, email: auth.email, plan: decoded.planType?.capitalized, windows: windows)
            default: break
            }
        } catch {}
        return await logFallback(dir: dir, now: now, email: auth.email, result: result)
    }

    private func logFallback(
        dir: URL, now: Date, email: String?,
        result: (AccountStatus, String?, String?, [RateLimitWindow]) -> AccountUsage
    ) async -> AccountUsage {
        let source = CodexSource(rootDirectory: dir.appendingPathComponent("sessions", isDirectory: true))
        let usage = await source.load(since: now.addingTimeInterval(-7 * 86_400), now: now)
        return usage.rateLimits.isEmpty
            ? result(.unavailable("Couldn't reach Codex"), email, nil, [])
            : result(.ok, email, nil, usage.rateLimits.map {
                var window = $0
                window.label = Self.label(seconds: $0.windowMinutes * 60)
                return window
            })
    }
}
