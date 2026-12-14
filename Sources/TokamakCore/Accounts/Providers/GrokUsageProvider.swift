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
        runCommand: @Sendable @escaping (URL, [String], TimeInterval) async throws -> (status: Int32, stdout: Data) = GrokUsageProvider.runProcess,
        candidateBinaries: [URL] = GrokUsageProvider.defaultBinaries,
        fileExists: @Sendable @escaping (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path) }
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
        guard let binary = candidateBinaries.first(where: fileExists) else { return result(.unavailable("Grok CLI not found")) }
        let output: (status: Int32, stdout: Data)
        do { output = try await runCommand(binary, ["usage", "--json"], 15) } catch { return result(.unavailable("Grok didn't respond")) }
        guard output.status == 0 else { return result(.unavailable("Grok usage failed")) }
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

    private struct TimedOut: Error {}

    /// Runs the binary, reads stdout to EOF (no pipe-buffer deadlock), and terminates it after `timeout`.
    public static let runProcess: RunCommand = { url, args, timeout in
        let process = Process()
        process.executableURL = url
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let gate = Gate()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(status: Int32, stdout: Data), Error>) in
            do { try process.run() } catch { cont.resume(throwing: error); return }
            // Whoever wins the gate resumes the continuation, so it fires exactly once even if EOF never comes.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard gate.claim() else { return }
                cont.resume(throwing: TimedOut())
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            DispatchQueue.global().async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if gate.claim() { cont.resume(returning: (process.terminationStatus, data)) }
            }
        }
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if claimed { return false }; claimed = true; return true }
}
