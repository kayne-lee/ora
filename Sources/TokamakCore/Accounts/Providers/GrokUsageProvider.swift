import Foundation

public struct GrokUsageProvider: AccountUsageProvider {
    public typealias RunCommand = @Sendable (URL, [String], TimeInterval) async throws -> (status: Int32, stdout: Data)

    public var service: AccountService { .grok }

    private let runCommand: RunCommand
    private let candidateBinaries: [URL]
    private let fileExists: @Sendable (URL) -> Bool

    public static var defaultBinaries: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".grok/bin/grok"),
            home.appendingPathComponent(".local/bin/grok"),
            URL(fileURLWithPath: "/opt/homebrew/bin/grok"),
            URL(fileURLWithPath: "/usr/local/bin/grok"),
        ]
    }

    public init(
        runCommand: @escaping RunCommand = { try await CLIRunner.run($0, $1, timeout: $2) },
        candidateBinaries: [URL] = GrokUsageProvider.defaultBinaries,
        fileExists: @Sendable @escaping (URL) -> Bool = CLIRunner.isExecutable
    ) {
        self.runCommand = runCommand
        self.candidateBinaries = candidateBinaries
        self.fileExists = fileExists
    }

    public func discover(configDirectory: String?) async -> DiscoveredLogin? {
        let usage = await fetchUsage(for: ConnectedAccount(service: .grok), now: Date())
        return usage.status == .ok ? DiscoveredLogin(email: nil, plan: usage.plan) : nil
    }

    public func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        func result(_ status: AccountStatus, plan: String? = nil, windows: [RateLimitWindow] = []) -> AccountUsage {
            AccountUsage(account: account, plan: plan, windows: windows, status: status, fetchedAt: now)
        }
        guard let binary = CLIRunner.locate(candidateBinaries, fileExists: fileExists) else { return result(.unavailable("Grok CLI not found")) }
        let output: (status: Int32, stdout: Data)
        do { output = try await runCommand(binary, ["usage", "--json"], 15) } catch { return result(.unavailable("Grok didn't respond")) }
        guard output.status == 0 else { return result(.unavailable("Grok usage failed. Run grok to check your login.")) }
        guard let json = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
              let status = json["status"] as? String else { return result(.unavailable("Unexpected response")) }
        guard status == "ok" else {
            return result(.unavailable(status == "managedByTeam" ? "Usage limits are managed by your team" : status))
        }
        let monthly = (json["period"] as? String) == "monthly"
        let window = RateLimitWindow(
            id: monthly ? "monthly" : "weekly",
            label: monthly ? "Monthly" : "Weekly",
            usedPercent: (json["usedPercent"] as? Double) ?? 0,
            windowMinutes: monthly ? 43200 : 10080,
            resetsAt: (json["resetsAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) })
        return result(.ok, plan: json["plan"] as? String, windows: [window])
    }
}
