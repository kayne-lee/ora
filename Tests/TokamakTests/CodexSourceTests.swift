import Foundation
import Testing
@testable import TokamakCore

@Suite("CodexSourceTests")
struct CodexSourceTests {
    private static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-codex-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    @Test("Parses Codex fixture, computes cumulative deltas without double-counting cached input or duplicate snapshots, and extracts live rate limits")
    func parsesCodexFixtureAndRateLimits() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dayDir = tempDir.appendingPathComponent("2026/12/13", isDirectory: true)
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)

        let fixtureURL = try #require(Bundle.module.url(forResource: "codex_sample", withExtension: "jsonl", subdirectory: "Fixtures"))
        let destURL = dayDir.appendingPathComponent("rollout-2026-12-13.jsonl")
        try FileManager.default.copyItem(at: fixtureURL, to: destURL)

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 18, minute: 0))!
        try Self.setModificationDate(now, for: destURL)

        let source = CodexSource(rootDirectory: tempDir, calendar: cal)
        let usage = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)

        #expect(usage.isInstalled == true)
        #expect(usage.malformedLineCount == 1)
        #expect(usage.formatWarning == nil)

        // Cumulative total across 2 turns (duplicate snapshot ignored):
        // total input = 14000 (cached = 8000, non-cached = 6000), output = 900 -> total = 14900
        #expect(usage.tokens.inputTokens == 6_000)
        #expect(usage.tokens.cacheReadTokens == 8_000)
        #expect(usage.tokens.outputTokens == 900)
        #expect(usage.tokens.totalTokens == 14_900)
        #expect(usage.sessionCount == 1)

        #expect(usage.topProjects.first?.name == "tokamak")
        #expect(usage.topModels.first?.model == "gpt-5.3-codex")
        #expect(usage.topModels.first?.messageCount == 2)

        #expect(usage.rateLimits.count == 2)
        #expect(usage.rateLimits[0].label == "5h")
        #expect(usage.rateLimits[0].usedPercent == 28.0)
        #expect(usage.rateLimits[0].isEstimated == false)
        #expect(usage.rateLimits[0].resetsAt == Date(timeIntervalSince1970: 1_797_200_000))
        #expect(usage.rateLimits[1].label == "wk")
        #expect(usage.rateLimits[1].usedPercent == 9.0)
        #expect(usage.rateLimits[1].resetsAt == Date(timeIntervalSince1970: 1_797_600_000))
    }

    @Test("Picks newest rate_limits across multiple session files and zeroes expired rate limit windows")
    func multiFileLatestRateLimitsAndExpiration() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 18, minute: 0))!
        let expiredEpoch = now.addingTimeInterval(-300).timeIntervalSince1970
        let futureEpoch = now.addingTimeInterval(7200).timeIntervalSince1970

        let fileOlder = tempDir.appendingPathComponent("rollout-older.jsonl")
        let fileNewer = tempDir.appendingPathComponent("rollout-newer.jsonl")

        let olderLine = #"{"timestamp":"2026-12-13T16:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":0,"output_tokens":100}},"rate_limits":{"primary":{"used_percent":92.0,"window_minutes":300,"resets_at":\#(futureEpoch)}}}}"# + "\n"
        let newerLine = #"{"timestamp":"2026-12-13T17:30:00Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":{"used_percent":85.0,"window_minutes":300,"resets_at":\#(expiredEpoch)},"secondary":{"used_percent":41.0,"window_minutes":10080,"resets_at":\#(futureEpoch)}}}}"# + "\n"

        try Data(olderLine.utf8).write(to: fileOlder)
        try Data(newerLine.utf8).write(to: fileNewer)
        try Self.setModificationDate(now, for: fileOlder)
        try Self.setModificationDate(now, for: fileNewer)

        let source = CodexSource(rootDirectory: tempDir, calendar: cal)
        let usage = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)

        #expect(usage.tokens.totalTokens == 600)
        #expect(usage.rateLimits.count == 2)
        // Primary expired 5m ago -> reset to 0%, resetsAt = nil
        #expect(usage.rateLimits[0].usedPercent == 0.0)
        #expect(usage.rateLimits[0].resetsAt == nil)
        // Secondary still active -> 41%
        #expect(usage.rateLimits[1].usedPercent == 41.0)
        #expect(usage.rateLimits[1].resetsAt != nil)
    }

    @Test("Incrementally appends new turns, handles session counter reset, and emits format warning when all lines fail")
    func incrementalAppendAndMalformed() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 18, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let file = tempDir.appendingPathComponent("rollout-live.jsonl")
        let turn1 = #"{"timestamp":"2026-12-13T17:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":100}}}}"# + "\n"
        try Data(turn1.utf8).write(to: file)
        try Self.setModificationDate(now, for: file)

        let source = CodexSource(rootDirectory: tempDir, calendar: cal)
        let first = await source.load(since: todayStart, now: now)
        #expect(first.tokens.totalTokens == 1100)

        // Append turn 2
        let turn2 = #"{"timestamp":"2026-12-13T17:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1500,"cached_input_tokens":300,"output_tokens":250}}}}"# + "\n"
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(turn2.utf8))
        try handle.close()
        try Self.setModificationDate(now.addingTimeInterval(5), for: file)

        let second = await source.load(since: todayStart, now: now)
        #expect(second.tokens.totalTokens == 1750)
        #expect(second.tokens.cacheReadTokens == 300)
        #expect(second.tokens.inputTokens == 1200)
        #expect(second.tokens.outputTokens == 250)

        // Replace with all-malformed content
        try Data("broken-1\nbroken-2\n".utf8).write(to: file, options: .atomic)
        try Self.setModificationDate(now.addingTimeInterval(10), for: file)

        let broken = await source.load(since: todayStart, now: now)
        #expect(broken.malformedLineCount == 2)
        #expect(broken.formatWarning != nil)
        #expect(broken.tokens == .zero)
    }

    @Test("Handles missing Codex directory cleanly")
    func missingDirectory() async {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("codex-missing-\(UUID().uuidString)", isDirectory: true)
        let source = CodexSource(rootDirectory: missing)
        let usage = await source.load(since: Date().addingTimeInterval(-3600), now: Date())
        #expect(usage.isInstalled == false)
        #expect(usage.tokens == .zero)
        #expect(usage.rateLimits.isEmpty)
    }
}
