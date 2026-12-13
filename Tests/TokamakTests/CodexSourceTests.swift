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

    @Test("Picks newest valid rate_limits across files, preserves weekly limits up to 168h old, ignores empty rate_limits, and zeroes expired windows")
    func multiFileRateLimitsWeeklyWindowAndExpiration() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        // 00:30 UTC on Dec 13 -> sevenDayStart is Dec 7 00:00 (144.5h ago), while 168h weekly window reaches Dec 6 00:30!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0, minute: 30))!
        let sixAndHalfDaysAgo = now.addingTimeInterval(-6.5 * 86_400)
        let expiredEpoch = now.addingTimeInterval(-300).timeIntervalSince1970
        let futureEpoch = now.addingTimeInterval(7200).timeIntervalSince1970

        let fileWeekly = tempDir.appendingPathComponent("rollout-6.5d-ago.jsonl")
        let weeklyLine = #"{"timestamp":"2026-12-06T12:30:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":0,"output_tokens":100}},"rate_limits":{"primary":{"used_percent":80.0,"window_minutes":300,"resets_at":\#(expiredEpoch)},"secondary":{"used_percent":41.0,"window_minutes":10080,"resets_at":\#(futureEpoch)}}}}"# + "\n"
        // A newer event with empty/missing used_percent must NOT overwrite the valid rate_limits snapshot
        let emptyLimitsLine = #"{"timestamp":"2026-12-13T00:10:00Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":{"window_minutes":300}}}}"# + "\n"
        // A future clock-skewed event must NOT shadow valid snapshots
        let futureLimitsLine = #"{"timestamp":"2026-12-13T05:00:00Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":{"used_percent":99.0,"window_minutes":300,"resets_at":\#(futureEpoch)}}}}"# + "\n"

        try Data((weeklyLine + emptyLimitsLine + futureLimitsLine).utf8).write(to: fileWeekly)
        try Self.setModificationDate(sixAndHalfDaysAgo, for: fileWeekly)

        let source = CodexSource(rootDirectory: tempDir, calendar: cal)
        let usage = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)

        #expect(usage.rateLimits.count == 2)
        // Primary expired -> 0% and nil resetsAt
        #expect(usage.rateLimits[0].usedPercent == 0.0)
        #expect(usage.rateLimits[0].resetsAt == nil)
        // Weekly limit from 6.5 days ago preserved at 41%
        #expect(usage.rateLimits[1].usedPercent == 41.0)
        #expect(usage.rateLimits[1].resetsAt != nil)
    }

    @Test("Handles session counter reset/compaction, post-reset deltas, last_token_usage-only fallback, and unrelated payload shapes")
    func counterResetLastTokenFallbackAndUnrelatedEvents() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 18, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let file = tempDir.appendingPathComponent("rollout-reset.jsonl")
        let lines = [
            // Unrelated event type with completely different payload shape (array!) must not count as malformed
            #"{"timestamp":"2026-12-13T17:00:00Z","type":"response_item","payload":["arbitrary",123]}"#,
            // Turn 1: total 1000 in (200 cached), 100 out -> 1100
            #"{"timestamp":"2026-12-13T17:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":100}}}}"#,
            // Empty total_token_usage {} must not reset previousTotalUsage
            #"{"timestamp":"2026-12-13T17:02:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{}}}}"#,
            // Turn 2: compaction/reset where total drops to 400 in (50 cached), 40 out -> +440 (total 1540)
            #"{"timestamp":"2026-12-13T17:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":400,"cached_input_tokens":50,"output_tokens":40},"last_token_usage":{"input_tokens":400,"cached_input_tokens":50,"output_tokens":40}}}}"#,
            // Turn 3: post-reset delta to 700 in (150 cached), 90 out -> +300 in (+100 cached), +50 out = +350 (total 1890)
            #"{"timestamp":"2026-12-13T17:08:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":700,"cached_input_tokens":150,"output_tokens":90}}}}"#,
            // Turn 4: last_token_usage-only fallback -> +200 in (0 cached), +50 out = +250 (total 2140)
            #"{"timestamp":"2026-12-13T17:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":200,"cached_input_tokens":0,"output_tokens":50}}}}"#
        ].joined(separator: "\n") + "\n"

        try Data(lines.utf8).write(to: file)
        try Self.setModificationDate(now, for: file)

        let source = CodexSource(rootDirectory: tempDir, calendar: cal)
        let usage = await source.load(since: todayStart, now: now)

        #expect(usage.malformedLineCount == 0)
        #expect(usage.tokens.totalTokens == 2_140)
        #expect(usage.tokens.cacheReadTokens == 350) // 200 + 50 + 100 + 0
        #expect(usage.tokens.inputTokens == 1_550)   // 800 + 350 + 200 + 200
        #expect(usage.tokens.outputTokens == 240)    // 100 + 40 + 50 + 50
    }

    @Test("Range transition Today -> 30d -> Today isolates out-of-window files, malformed counts, format warnings, and stale rate limits")
    func rangeTransitionIsolation() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))!
        let oldDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 0))!
        let futureEpoch = now.addingTimeInterval(3600).timeIntervalSince1970

        let oldFile = tempDir.appendingPathComponent("rollout-old.jsonl")
        let oldContent = """
        bad-old-codex-line
        {"timestamp":"2026-11-25T10:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":0,"output_tokens":100}},"rate_limits":{"primary":{"used_percent":77.0,"window_minutes":300,"resets_at":\(futureEpoch)}}}}
        """ + "\n"
        try Data(oldContent.utf8).write(to: oldFile)
        try Self.setModificationDate(oldDate, for: oldFile)

        let todayFile = tempDir.appendingPathComponent("rollout-today.jsonl")
        try Data("bad-today-codex-line\n".utf8).write(to: todayFile)
        try Self.setModificationDate(now, for: todayFile)

        let source = CodexSource(rootDirectory: tempDir, calendar: cal)

        let todayFirst = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(todayFirst.malformedLineCount == 1)
        #expect(todayFirst.formatWarning != nil)
        #expect(todayFirst.rateLimits.isEmpty)

        let thirtyDays = await source.load(since: UsageRange.thirtyDays.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(thirtyDays.tokens.totalTokens == 600)
        #expect(thirtyDays.malformedLineCount == 2)
        #expect(thirtyDays.formatWarning == nil)
        #expect(thirtyDays.rateLimits.first?.usedPercent == 77.0)

        let todayAfterShrink = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(todayAfterShrink.tokens.totalTokens == 0)
        #expect(todayAfterShrink.malformedLineCount == 1)
        #expect(todayAfterShrink.formatWarning != nil)
        #expect(todayAfterShrink.rateLimits.isEmpty)
    }

    @Test("Incrementally appends new turns and emits format warning when replaced with malformed content")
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
