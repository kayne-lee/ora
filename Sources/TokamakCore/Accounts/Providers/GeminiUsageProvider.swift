import Foundation

/// Reads Gemini CLI's OAuth creds (read-only, never refreshed) and asks Code Assist for per-model quota.
public struct GeminiUsageProvider: AccountUsageProvider {
    public let service = AccountService.gemini
    private let http: HTTPClient
    private let homeDirectory: URL

    private static let base = "https://cloudcode-pa.googleapis.com/v1internal:"
    private static let signIn = AccountStatus.signInAgain(hint: "Run gemini to sign in again")

    public init(http: HTTPClient = URLSession.shared, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.http = http
        self.homeDirectory = homeDirectory
    }

    private func directory(_ configDirectory: String?) -> URL {
        guard let configDirectory else { return homeDirectory.appendingPathComponent(".gemini", isDirectory: true) }
        return URL(fileURLWithPath: (configDirectory as NSString).expandingTildeInPath, isDirectory: true)
    }

    private func readJSON(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    public func discover(configDirectory: String?) async -> DiscoveredLogin? {
        let dir = directory(configDirectory)
        guard readJSON(dir.appendingPathComponent("oauth_creds.json")) != nil else { return nil }
        return DiscoveredLogin(email: readJSON(dir.appendingPathComponent("google_accounts.json"))?["active"] as? String)
    }

    public func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        let dir = directory(account.configDirectory)
        let email = readJSON(dir.appendingPathComponent("google_accounts.json"))?["active"] as? String
        func result(_ status: AccountStatus, plan: String? = nil, windows: [RateLimitWindow] = []) -> AccountUsage {
            AccountUsage(account: account, email: email, plan: plan, windows: windows, status: status, fetchedAt: now)
        }

        guard let creds = readJSON(dir.appendingPathComponent("oauth_creds.json")),
              let token = creds["access_token"] as? String,
              let expiry = (creds["expiry_date"] as? NSNumber)?.doubleValue,
              expiry / 1000 > now.timeIntervalSince1970
        else { return result(Self.signIn) }

        do {
            let (loadData, loadStatus) = try await post("loadCodeAssist", token: token, body: [
                "metadata": ["ideType": "IDE_UNSPECIFIED", "platform": "PLATFORM_UNSPECIFIED", "pluginType": "GEMINI"],
            ])
            if let failure = Self.failure(loadStatus) { return result(failure) }
            let load = (try? JSONSerialization.jsonObject(with: loadData) as? [String: Any]) ?? [:]
            let tier = load["currentTier"] as? [String: Any]
            let plan: String? = switch tier?["id"] as? String {
            case "free-tier": "Free"
            case "standard-tier": "Standard"
            default: tier?["name"] as? String
            }
            guard let project = load["cloudaicompanionProject"] as? String else {
                return result(.unavailable("Gemini doesn't report limits for this account"), plan: plan)
            }

            let (quotaData, quotaStatus) = try await post("retrieveUserQuota", token: token, body: ["project": project])
            if let failure = Self.failure(quotaStatus) { return result(failure, plan: plan) }
            let buckets = ((try? JSONSerialization.jsonObject(with: quotaData) as? [String: Any])?["buckets"] as? [[String: Any]]) ?? []
            let windows = buckets.compactMap(Self.window)
            guard !windows.isEmpty else {
                return result(.unavailable("Gemini doesn't report limits for this account"), plan: plan)
            }
            return result(.ok, plan: plan, windows: windows)
        } catch {
            return result(.unavailable(error.localizedDescription))
        }
    }

    private func post(_ method: String, token: String, body: [String: Any]) async throws -> (Data, Int) {
        var request = URLRequest(url: URL(string: Self.base + method)!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await http.send(request)
        return (data, response.statusCode)
    }

    private static func failure(_ status: Int) -> AccountStatus? {
        switch status {
        case 200..<300: nil
        case 401, 403: signIn
        case 429: .rateLimited
        default: .unavailable("Gemini returned HTTP \(status)")
        }
    }

    private static func window(_ bucket: [String: Any]) -> RateLimitWindow? {
        guard let model = bucket["modelId"] as? String, let remaining = bucket["remainingFraction"] as? Double else { return nil }
        let words = model.replacingOccurrences(of: "gemini-", with: "").split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
        let used = ((1 - remaining) * 100 * 1e6).rounded() / 1e6
        let reset = (bucket["resetTime"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        return RateLimitWindow(
            id: model, label: "Daily · " + words.joined(separator: " "),
            usedPercent: used, windowMinutes: 1440, resetsAt: reset
        )
    }
}
