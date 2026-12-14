import Foundation
import Testing
@testable import TokamakCore

@Suite("AgyUsageProvider")
struct AgyUsageProviderTests {
    static let sample = #"""
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","buckets":[
        {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.25,"reset_time":"2026-12-20T15:14:49Z"},
        {"id":"gemini-5h","window":"5h","remaining_fraction":0.5,"reset_time":"2026-12-14T07:12:22Z"}]},
      {"name":"Claude and GPT models","buckets":[
        {"id":"3p-5h","window":"5h","remaining_fraction":1}]}]}}}
    """#

    private func run(status: Int32 = 0, _ stdout: String, binary: Bool = true) async -> AccountUsage {
        let provider = AgyUsageProvider(
            runCommand: { _, args, _ in
                #expect(args == ["usage", "--json"])
                return (status, Data(stdout.utf8))
            },
            candidateBinaries: [URL(fileURLWithPath: "/x/agy")], fileExists: { _ in binary })
        return await provider.fetchUsage(for: ConnectedAccount(service: .gemini), now: Date())
    }

    @Test func parsesGroups() async {
        let usage = await run(Self.sample)
        #expect(usage.status == .ok)
        #expect(usage.windows.map(\.id) == ["gemini-weekly", "gemini-5h", "3p-5h"])
        #expect(usage.windows.map(\.label) == ["Gemini · Weekly", "Gemini · 5-hour", "Claude and GPT · 5-hour"])
        #expect(usage.windows.map(\.usedPercent) == [75, 50, 0])
        #expect(usage.windows.map(\.windowMinutes) == [10080, 300, 300])
        #expect(usage.windows[0].resetsAt == (try? Date("2026-12-20T15:14:49Z", strategy: .iso8601)))
        #expect(usage.windows[2].resetsAt == nil)
    }

    @Test func failureMeansSignIn() async {
        #expect(await run(status: 1, "").status == .signInAgain(hint: "Run agy login to sign in again"))
        #expect(await run(#"{"status":"ERROR"}"#).status == .signInAgain(hint: "Run agy login to sign in again"))
    }

    @Test func missingBinary() async {
        #expect(await run(Self.sample, binary: false).status == .unavailable("Antigravity CLI not found"))
    }

    @Test func emptyGroupsUnavailable() async {
        #expect(await run(#"{"status":"SUCCESS","command":{"data":{"groups":[]}}}"#).status == .unavailable("Unexpected response"))
    }
}
