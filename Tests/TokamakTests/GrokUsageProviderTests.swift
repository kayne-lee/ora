import Foundation
import Testing
@testable import TokamakCore

@Suite("GrokUsageProvider")
struct GrokUsageProviderTests {
    private static let okJSON = #"{"status":"ok","plan":"Plus","period":"weekly","usedPercent":100.0,"resetsAt":"2026-12-17T20:28:02Z","payAsYouGo":{"mode":"limited","usedCents":0,"limitCents":100},"partialFailure":null}"#

    private final class Calls: @unchecked Sendable {
        var urls: [URL] = []
        var args: [[String]] = []
    }

    private let bin = URL(fileURLWithPath: "/fake/grok")
    private let account = ConnectedAccount(service: .grok)

    private func provider(
        calls: Calls = Calls(),
        exists: Bool = true,
        result: @escaping @Sendable () throws -> (status: Int32, stdout: Data)
    ) -> GrokUsageProvider {
        GrokUsageProvider(
            runCommand: { url, args, _ in
                calls.urls.append(url); calls.args.append(args)
                return try result()
            },
            candidateBinaries: [bin],
            fileExists: { _ in exists }
        )
    }

    private func ok(_ s: String) -> @Sendable () throws -> (status: Int32, stdout: Data) {
        { (0, Data(s.utf8)) }
    }

    @Test func parsesWeekly() async {
        let calls = Calls()
        let usage = await provider(calls: calls, result: ok(Self.okJSON)).fetchUsage(for: account, now: Date())
        #expect(usage.status == .ok)
        #expect(usage.plan == "Plus")
        #expect(usage.windows == [RateLimitWindow(
            id: "weekly", label: "Weekly", usedPercent: 100, windowMinutes: 10080,
            resetsAt: ISO8601DateFormatter().date(from: "2026-12-17T20:28:02Z"))])
        #expect(calls.args == [["usage", "--json"]])
    }

    @Test func parsesMonthly() async {
        let json = Self.okJSON.replacingOccurrences(of: "weekly", with: "monthly")
        let usage = await provider(result: ok(json)).fetchUsage(for: account, now: Date())
        #expect(usage.windows.first?.label == "Monthly")
        #expect(usage.windows.first?.windowMinutes == 43200)
    }

    @Test func managedByTeam() async {
        let usage = await provider(result: ok(#"{"status":"managedByTeam"}"#)).fetchUsage(for: account, now: Date())
        #expect(usage.status == .unavailable("Usage limits are managed by your team"))
    }

    @Test func otherStatus() async {
        let usage = await provider(result: ok(#"{"status":"loggedOut"}"#)).fetchUsage(for: account, now: Date())
        #expect(usage.status == .unavailable("loggedOut"))
    }

    @Test func notFound() async {
        let calls = Calls()
        let usage = await provider(calls: calls, exists: false, result: ok(Self.okJSON)).fetchUsage(for: account, now: Date())
        #expect(usage.status == .unavailable("Grok CLI not found"))
        #expect(calls.urls.isEmpty)
    }

    @Test func runnerErrors() async {
        struct Boom: Error {}
        var usage = await provider(result: { throw Boom() }).fetchUsage(for: account, now: Date())
        #expect(usage.status == .unavailable("Grok didn't respond"))
        usage = await provider(result: { (1, Data()) }).fetchUsage(for: account, now: Date())
        #expect(usage.status == .unavailable("Grok usage failed"))
        usage = await provider(result: ok("nope")).fetchUsage(for: account, now: Date())
        #expect(usage.status == .unavailable("Unexpected response"))
    }

    @Test func firstExistingCandidateWins() async {
        let calls = Calls()
        let a = URL(fileURLWithPath: "/a/grok"), b = URL(fileURLWithPath: "/b/grok")
        let p = GrokUsageProvider(
            runCommand: { url, _, _ in calls.urls.append(url); return (0, Data(Self.okJSON.utf8)) },
            candidateBinaries: [a, b],
            fileExists: { $0 == b })
        _ = await p.fetchUsage(for: account, now: Date())
        #expect(calls.urls == [b])
    }

    @Test func discover() async {
        #expect(await provider(result: ok(Self.okJSON)).discover(configDirectory: nil) == DiscoveredLogin(email: nil, plan: "Plus"))
        #expect(await provider(exists: false, result: ok(Self.okJSON)).discover(configDirectory: nil) == nil)
    }

    @Test func runProcessReturnsOutput() async throws {
        let r = try await GrokUsageProvider.runProcess(URL(fileURLWithPath: "/bin/echo"), ["hi"], 5)
        #expect(r.status == 0)
        #expect(String(decoding: r.stdout, as: UTF8.self) == "hi\n")
    }

    @Test func runProcessTimesOut() async {
        let start = Date()
        await #expect(throws: (any Error).self) {
            _ = try await GrokUsageProvider.runProcess(URL(fileURLWithPath: "/bin/sleep"), ["10"], 0.5)
        }
        #expect(Date().timeIntervalSince(start) < 3)
    }
}
