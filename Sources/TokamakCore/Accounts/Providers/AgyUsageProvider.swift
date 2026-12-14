import Foundation

// Reads Antigravity quota through `agy usage --json` (live check 2026-12-13): command.data.groups[] each have a name
// ("Gemini Models", "Claude and GPT models") and buckets[] {id, window ("weekly" | "5h"), remaining_fraction, reset_time?}.
// It's a local command: no model turn, no cost. The `gemini` service case is kept so saved accounts still load.
public struct AgyUsageProvider: AccountUsageProvider {
    public typealias RunCommand = @Sendable (URL, [String], TimeInterval) async throws -> (status: Int32, stdout: Data)

    public let service = AccountService.gemini

    private static let signIn = AccountStatus.signInAgain(hint: "Run agy login to sign in again")

    private let runCommand: RunCommand
    private let candidateBinaries: [URL]
    private let fileExists: @Sendable (URL) -> Bool

    public static var defaultBinaries: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
        ]
    }

    public init(
        runCommand: @escaping RunCommand = { try await CLIRunner.run($0, $1, timeout: $2) },
        candidateBinaries: [URL] = AgyUsageProvider.defaultBinaries,
        fileExists: @Sendable @escaping (URL) -> Bool = CLIRunner.isExecutable
    ) {
        self.runCommand = runCommand
        self.candidateBinaries = candidateBinaries
        self.fileExists = fileExists
    }

    public func discover(configDirectory: String?) async -> DiscoveredLogin? {
        let usage = await fetchUsage(for: ConnectedAccount(service: .gemini), now: Date())
        return usage.status == .ok ? DiscoveredLogin(email: nil) : nil
    }

    public func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        func result(_ status: AccountStatus, windows: [RateLimitWindow] = []) -> AccountUsage {
            AccountUsage(account: account, windows: windows, status: status, fetchedAt: now)
        }
        guard let binary = CLIRunner.locate(candidateBinaries, fileExists: fileExists) else {
            return result(.unavailable("Antigravity CLI not found"))
        }
        let output: (status: Int32, stdout: Data)
        do { output = try await runCommand(binary, ["usage", "--json"], 30) } catch {
            return result(.unavailable("Antigravity didn't respond"))
        }
        guard output.status == 0,
              let json = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
              json["status"] as? String == "SUCCESS"
        else { return result(Self.signIn) }
        let groups = ((json["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]] ?? []
        let windows = groups.flatMap { group in
            ((group["buckets"] as? [[String: Any]]) ?? []).compactMap { Self.window($0, group: group["name"] as? String ?? "") }
        }
        return windows.isEmpty ? result(.unavailable("Unexpected response")) : result(.ok, windows: windows)
    }

    static func window(_ bucket: [String: Any], group: String) -> RateLimitWindow? {
        guard let id = bucket["id"] as? String, let remaining = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue
        else { return nil }
        let weekly = bucket["window"] as? String == "weekly"
        let name = group.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
        // Keep the label inside the popover's 86 pt label column.
        let shortName = name == "Claude and GPT" ? "Claude/GPT" : name
        return RateLimitWindow(
            id: id, label: "\(shortName) · \(weekly ? "Wk" : "5h")",
            usedPercent: ((1 - remaining) * 100 * 1e6).rounded() / 1e6,
            windowMinutes: weekly ? 10080 : 300,
            resetsAt: (bucket["reset_time"] as? String).flatMap { try? Date($0, strategy: .iso8601) })
    }
}
