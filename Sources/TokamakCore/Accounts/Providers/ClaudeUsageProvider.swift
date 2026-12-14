import Foundation

// Reads Claude usage through the Claude Code CLI, so Tokamak never touches its Keychain token (live check 2026-12-13):
// - `claude auth status --json` -> {loggedIn, email, subscriptionType ("pro", "max"), orgName, ...}.
// - `claude -p /usage --output-format json --no-session-persistence` -> {is_error, result}; `result` is text with
//   lines like "Current session: 72% used · 1h 25m of 5h · resets Dec 14 at 1:20am (America/Toronto)".
//   It's a local command: no model turn, no cost, and no session file is saved.
// A custom config folder is selected with CLAUDE_CONFIG_DIR.

public struct ClaudeUsageProvider: AccountUsageProvider {
    public typealias RunCommand = @Sendable (URL, [String], TimeInterval, [String: String]) async throws -> (status: Int32, stdout: Data)

    public let service = AccountService.claude

    private static let signIn = AccountStatus.signInAgain(hint: "Run claude to sign in again")

    private let runCommand: RunCommand
    private let candidateBinaries: [URL]
    private let fileExists: @Sendable (URL) -> Bool
    private let homeDirectory: URL

    public static var defaultBinaries: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            home.appendingPathComponent(".local/bin/claude"),
            home.appendingPathComponent(".claude/local/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ]
    }

    public init(
        // Run from the temp directory so the CLI never picks up a project's settings.
        runCommand: @escaping RunCommand = {
            try await CLIRunner.run($0, $1, timeout: $2, environment: $3,
                                    currentDirectory: FileManager.default.temporaryDirectory)
        },
        candidateBinaries: [URL] = ClaudeUsageProvider.defaultBinaries,
        fileExists: @Sendable @escaping (URL) -> Bool = CLIRunner.isExecutable,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.runCommand = runCommand
        self.candidateBinaries = candidateBinaries
        self.fileExists = fileExists
        self.homeDirectory = homeDirectory
    }

    public func discover(configDirectory: String?) async -> DiscoveredLogin? {
        guard let binary = CLIRunner.locate(candidateBinaries, fileExists: fileExists) else { return nil }
        return await login(binary, environment(configDirectory))
    }

    public func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        func result(_ status: AccountStatus, _ login: DiscoveredLogin? = nil, windows: [RateLimitWindow] = []) -> AccountUsage {
            AccountUsage(account: account, email: login?.email, plan: login?.plan, windows: windows, status: status, fetchedAt: now)
        }
        guard let binary = CLIRunner.locate(candidateBinaries, fileExists: fileExists) else {
            return result(.unavailable("Claude Code CLI not found"))
        }
        let env = environment(account.configDirectory)
        let output: (status: Int32, stdout: Data)
        do {
            output = try await runCommand(binary, ["-p", "/usage", "--output-format", "json", "--no-session-persistence"], 30, env)
        } catch { return result(.unavailable("Claude didn't respond")) }
        guard output.status == 0 else { return result(Self.signIn) }
        guard let json = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
              let text = json["result"] as? String
        else { return result(.unavailable("Unexpected response")) }
        if json["is_error"] as? Bool == true { return result(Self.signIn) }

        let windows = Self.parseWindows(text, now: now)
        guard !windows.isEmpty else {
            let lower = text.lowercased()
            let loggedOut = lower.contains("not logged in") || lower.contains("/login")
            return result(loggedOut ? Self.signIn : .unavailable("Unexpected response"))
        }
        return result(.ok, await login(binary, env), windows: windows)
    }

    // MARK: - Helpers

    private func environment(_ configDirectory: String?) -> [String: String] {
        guard let configDirectory else { return [:] }
        let path = configDirectory.hasPrefix("~")
            ? homeDirectory.path + configDirectory.dropFirst()
            : configDirectory
        return ["CLAUDE_CONFIG_DIR": path]
    }

    private func login(_ binary: URL, _ env: [String: String]) async -> DiscoveredLogin? {
        guard let output = try? await runCommand(binary, ["auth", "status", "--json"], 15, env), output.status == 0,
              let json = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
              json["loggedIn"] as? Bool == true
        else { return nil }
        let plan = (json["subscriptionType"] as? String).flatMap { $0.isEmpty ? nil : $0.capitalized }
        return DiscoveredLogin(email: json["email"] as? String, plan: plan)
    }

    static func parseWindows(_ text: String, now: Date) -> [RateLimitWindow] {
        text.split(whereSeparator: \.isNewline).compactMap { line -> RateLimitWindow? in
            guard let m = line.firstMatch(
                of: #/^\s*Current (?:(session)|week \((.+?)\)):\s*([\d.]+)% used(?:.*?resets (.+?) \(([^)]+)\))?/#),
                let used = Double(m.3)
            else { return nil }
            let resetsAt = m.4.flatMap { parseReset(String($0), timeZone: m.5.flatMap { TimeZone(identifier: String($0)) }, now: now) }
            if m.1 != nil {
                return RateLimitWindow(id: "five_hour", label: "5-hour", usedPercent: used, windowMinutes: 300, resetsAt: resetsAt)
            }
            let model = String(m.2 ?? "")
            let all = model == "all models"
            return RateLimitWindow(
                id: all ? "seven_day" : "seven_day_\(model.lowercased())",
                label: all ? "Weekly" : "Weekly (\(model))",
                usedPercent: used, windowMinutes: 10080, resetsAt: resetsAt)
        }
    }

    /// "Dec 14 at 1:20am" / "Dec 18 at 6am" in `timeZone`; the CLI omits the year, so take now's, or next year's if
    /// that would be over a day in the past.
    static func parseReset(_ when: String, timeZone: TimeZone?, now: Date) -> Date? {
        let tz = timeZone ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let year = calendar.component(.year, from: now)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = tz
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        for format in ["MMM d 'at' h:mma yyyy", "MMM d 'at' ha yyyy"] {
            formatter.dateFormat = format
            guard let date = formatter.date(from: "\(when) \(year)") else { continue }
            return date < now.addingTimeInterval(-86_400) ? calendar.date(byAdding: .year, value: 1, to: date) : date
        }
        return nil
    }
}
