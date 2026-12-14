import Foundation
import Testing
@testable import TokamakCore

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var _args: [[String]] = []
    private var _envs: [[String: String]] = []
    private var _timeouts: [TimeInterval] = []
    var args: [[String]] { lock.withLock { _args } }
    var envs: [[String: String]] { lock.withLock { _envs } }
    var timeouts: [TimeInterval] { lock.withLock { _timeouts } }
    func record(_ args: [String], _ timeout: TimeInterval, _ env: [String: String]) {
        lock.withLock { _args.append(args); _timeouts.append(timeout); _envs.append(env) }
    }
}

@Suite("ClaudeUsageProvider")
struct ClaudeUsageProviderTests {
    // Real `claude -p /usage` result text captured 2026-12-13.
    private static let fixture = """
    You are currently using your subscription to power your Claude Code usage

    Current session: 72% used · 1h 25m of 5h · resets Dec 14 at 1:20am (America/Toronto)
    Current week (all models): 63% used · day 3 of 7 · resets Dec 18 at 6am (America/Toronto)
    """
    private static let authOK = #"{"loggedIn":true,"email":"me@x.com","subscriptionType":"max","orgName":"Me"}"#

    private static let toronto = TimeZone(identifier: "America/Toronto")!

    private static func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0, tz: TimeZone = toronto) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    private let now = date(2026, 12, 13, 21)
    private let account = ConnectedAccount(service: .claude)

    private static func usageJSON(_ text: String, isError: Bool = false) -> Data {
        try! JSONSerialization.data(withJSONObject: ["is_error": isError, "result": text, "type": "result"])
    }

    private func provider(
        calls: Calls = Calls(),
        exists: Bool = true,
        auth: @escaping @Sendable () throws -> (status: Int32, stdout: Data) = { (0, Data(authOK.utf8)) },
        usage: @escaping @Sendable () throws -> (status: Int32, stdout: Data) = { (0, usageJSON(fixture)) }
    ) -> ClaudeUsageProvider {
        ClaudeUsageProvider(
            runCommand: { _, args, timeout, env in
                calls.record(args, timeout, env)
                return try args.first == "auth" ? auth() : usage()
            },
            candidateBinaries: [URL(fileURLWithPath: "/fake/claude")],
            fileExists: { _ in exists },
            homeDirectory: URL(fileURLWithPath: "/Users/me"))
    }

    private func windows(_ text: String, now: Date? = nil) async -> AccountUsage {
        await provider(usage: { (0, Self.usageJSON(text)) }).fetchUsage(for: account, now: now ?? self.now)
    }

    @Test func parsesRealOutput() async {
        let calls = Calls()
        let usage = await provider(calls: calls).fetchUsage(for: account, now: now)
        #expect(usage.status == .ok)
        #expect(usage.email == "me@x.com")
        #expect(usage.plan == "Max")
        #expect(usage.windows == [
            RateLimitWindow(id: "five_hour", label: "5-hour", usedPercent: 72, windowMinutes: 300,
                            resetsAt: Self.date(2026, 12, 14, 1, 20)),
            RateLimitWindow(id: "seven_day", label: "Weekly", usedPercent: 63, windowMinutes: 10080,
                            resetsAt: Self.date(2026, 12, 18, 6)),
        ])
        #expect(calls.args.contains(["-p", "/usage", "--output-format", "json", "--no-session-persistence"]))
        #expect(calls.envs.allSatisfy { $0["CLAUDE_CONFIG_DIR"] == nil })
    }

    @Test func modelWeekDecimalAndUnparseableReset() async {
        let usage = await windows("""
        Current week (Opus): 12.5% used · resets Dec 16 at 11:30pm (UTC)
        Current week (Sonnet): 3% used · resets whenever (UTC)
        """)
        #expect(usage.windows.map(\.id) == ["seven_day_opus", "seven_day_sonnet"])
        #expect(usage.windows.map(\.label) == ["Weekly (Opus)", "Weekly (Sonnet)"])
        #expect(usage.windows.map(\.usedPercent) == [12.5, 3])
        #expect(usage.windows.map(\.windowMinutes) == [10080, 10080])
        #expect(usage.windows[0].resetsAt == Self.date(2026, 12, 16, 23, 30, tz: TimeZone(identifier: "UTC")!))
        #expect(usage.windows[1].resetsAt == nil)
    }

    @Test func yearRollsOverIntoJanuary() async {
        let usage = await windows(
            "Current session: 10% used · resets Jan 2 at 5pm (UTC)", now: Self.date(2026, 12, 31, 12))
        #expect(usage.windows.first?.resetsAt == Self.date(2027, 1, 2, 17, tz: TimeZone(identifier: "UTC")!))
    }

    @Test func notFound() async {
        let calls = Calls()
        let usage = await provider(calls: calls, exists: false).fetchUsage(for: account, now: now)
        #expect(usage.status == .unavailable("Claude Code CLI not found"))
        #expect(calls.args.isEmpty)
        #expect(await provider(exists: false).discover(configDirectory: nil) == nil)
    }

    @Test func signInAgainCases() async {
        let signIn = AccountStatus.signInAgain(hint: "Run claude to sign in again")
        #expect(await provider(usage: { (0, Self.usageJSON("boom", isError: true)) })
            .fetchUsage(for: account, now: now).status == signIn)
        #expect(await provider(usage: { (1, Data()) }).fetchUsage(for: account, now: now).status == signIn)
        #expect(await windows("Not logged in · Please run /login").status == signIn)
    }

    @Test func garbageAndTimeout() async {
        #expect(await provider(usage: { (0, Data("nope".utf8)) }).fetchUsage(for: account, now: now).status
            == .unavailable("Unexpected response"))
        #expect(await windows("Nothing to see here").status == .unavailable("Unexpected response"))
        struct TimedOut: Error {}
        #expect(await provider(usage: { throw TimedOut() }).fetchUsage(for: account, now: now).status
            == .unavailable("Claude didn't respond"))
    }

    @Test func customFolderSetsConfigDir() async {
        let calls = Calls()
        _ = await provider(calls: calls)
            .fetchUsage(for: ConnectedAccount(service: .claude, configDirectory: "~/.claude-work"), now: now)
        #expect(!calls.envs.isEmpty)
        #expect(calls.envs.allSatisfy { $0["CLAUDE_CONFIG_DIR"] == "/Users/me/.claude-work" })
        #expect(calls.args.contains { $0.contains("--no-session-persistence") })
        #expect(calls.timeouts.contains(30))
    }

    @Test func discover() async {
        let calls = Calls()
        let found = await provider(calls: calls).discover(configDirectory: "/tmp/cc")
        #expect(found == DiscoveredLogin(email: "me@x.com", plan: "Max"))
        #expect(calls.args == [["auth", "status", "--json"]])
        #expect(calls.timeouts == [15])
        #expect(calls.envs == [["CLAUDE_CONFIG_DIR": "/tmp/cc"]])
        #expect(await provider(auth: { (0, Data(#"{"loggedIn":false}"#.utf8)) }).discover(configDirectory: nil) == nil)
        #expect(await provider(auth: { (1, Data()) }).discover(configDirectory: nil) == nil)
    }
}
