import Foundation
import Testing
@testable import TokamakCore

@Suite("ClaudeCodeSourceTests")
struct ClaudeCodeSourceTests {
    private static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-claude-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Parses fixture JSONL, deduplicates streamed chunks, groups projects & models, and skips malformed lines")
    func parsesFixtureAndDeduplicates() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let projectDir = tempDir.appendingPathComponent("-Users-kaynelee-repos-tokamak", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let fixtureURL = try #require(Bundle.module.url(forResource: "claude_sample", withExtension: "jsonl", subdirectory: "Fixtures"))
        let destURL = projectDir.appendingPathComponent("session.jsonl")
        try FileManager.default.copyItem(at: fixtureURL, to: destURL)

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 20, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let source = ClaudeCodeSource(
            rootDirectory: tempDir,
            fiveHourTokenBudget: 10_000,
            calendar: cal
        )
        let usage = await source.load(since: todayStart, now: now)

        #expect(usage.isInstalled == true)
        #expect(usage.malformedLineCount == 1)
        #expect(usage.formatWarning == nil)

        // Today entries:
        // msg_1 (deduped final chunk): 1000 in + 250 out + 2000 cache_create + 500 cache_read = 3750
        // req_2: 400 in + 100 out + 0 cache_create + 1500 cache_read = 2000
        // Total today = 5750 across 2 sessions
        #expect(usage.tokens.inputTokens == 1400)
        #expect(usage.tokens.outputTokens == 350)
        #expect(usage.tokens.cacheCreationTokens == 2000)
        #expect(usage.tokens.cacheReadTokens == 2000)
        #expect(usage.tokens.totalTokens == 5750)
        #expect(usage.sessionCount == 2)

        #expect(usage.topProjects.count == 1)
        #expect(usage.topProjects.first?.name == "tokamak")
        #expect(usage.topProjects.first?.sessionCount == 2)

        #expect(usage.topModels.count == 2)
        #expect(usage.topModels[0].model == "claude-opus-5-5")
        #expect(usage.topModels[0].tokens.totalTokens == 3750)
        #expect(usage.topModels[1].model == "claude-sonnet-4-5")
        #expect(usage.topModels[1].tokens.totalTokens == 2000)

        // 5h rolling window (15:00..20:00): both today records fall in window -> 5750 / 10000 = 57.5%
        let window = try #require(usage.rateLimits.first)
        #expect(abs(window.usedPercent - 57.5) < 0.001)
        #expect(window.isEstimated == true)
        #expect(window.resetsAt != nil)

        // Daily totals include Dec 10 entry (6000 tokens) + Dec 13 (5750 tokens) for 7d sparkline
        #expect(usage.dailyTotals.count == 2)
        #expect(usage.dailyTotals[0].tokens.totalTokens == 6000)
        #expect(usage.dailyTotals[1].tokens.totalTokens == 5750)

        // 7d range should include the Dec 10 entry too (5750 + 6000 = 11750)
        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: cal)
        let weekUsage = await source.load(since: sevenDayStart, now: now)
        #expect(weekUsage.tokens.totalTokens == 11_750)
        #expect(weekUsage.sessionCount == 3)
    }

    @Test("Incrementally reads appended lines, defers incomplete JSON writes, and handles truncation")
    func incrementalReadingAndTruncation() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let projectDir = tempDir.appendingPathComponent("-Users-dev-alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let logFile = projectDir.appendingPathComponent("run.jsonl")

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let line1 = #"{"timestamp":"2026-12-13T10:00:00Z","sessionId":"s1","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":100,"output_tokens":50}}}"# + "\n"
        try Data(line1.utf8).write(to: logFile)

        let source = ClaudeCodeSource(rootDirectory: tempDir, fiveHourTokenBudget: 1000, calendar: cal)
        let first = await source.load(since: todayStart, now: now)
        #expect(first.tokens.totalTokens == 150)
        #expect(first.malformedLineCount == 0)

        // Append a partial (in-flight) JSON line without closing brace/newline
        let partialStart = #"{"timestamp":"2026-12-13T10:05:00Z","sessionId":"s1","message":{"id":"m2""#
        let handle = try FileHandle(forWritingTo: logFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(partialStart.utf8))
        try handle.close()

        let duringPartial = await source.load(since: todayStart, now: now)
        #expect(duringPartial.tokens.totalTokens == 150)
        #expect(duringPartial.malformedLineCount == 0)

        // Complete the JSON line
        let partialEnd = #","model":"claude-opus-5-5","usage":{"input_tokens":200,"output_tokens":100}}}"# + "\n"
        let handle2 = try FileHandle(forWritingTo: logFile)
        try handle2.seekToEnd()
        try handle2.write(contentsOf: Data(partialEnd.utf8))
        try handle2.close()

        let afterComplete = await source.load(since: todayStart, now: now)
        #expect(afterComplete.tokens.totalTokens == 450)
        #expect(afterComplete.malformedLineCount == 0)

        // Truncate/replace file with a smaller log
        let replacement = #"{"timestamp":"2026-12-13T11:00:00Z","sessionId":"s2","message":{"id":"m3","model":"claude-opus-5-5","usage":{"input_tokens":80,"output_tokens":20}}}"# + "\n"
        try Data(replacement.utf8).write(to: logFile, options: .atomic)

        let afterTruncate = await source.load(since: todayStart, now: now)
        #expect(afterTruncate.tokens.totalTokens == 100)
        #expect(afterTruncate.sessionCount == 1)
    }

    @Test("Emits format warning when all lines are malformed and handles missing directory gracefully")
    func malformedFormatWarningAndMissingDir() async throws {
        let missingDir = FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent-\(UUID().uuidString)", isDirectory: true)
        let missingSource = ClaudeCodeSource(rootDirectory: missingDir)
        let missingUsage = await missingSource.load(since: Date().addingTimeInterval(-3600), now: Date())
        #expect(missingUsage.isInstalled == false)
        #expect(missingUsage.tokens == .zero)

        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let badFile = tempDir.appendingPathComponent("broken.jsonl")
        try Data("not-json-1\nnot-json-2\n".utf8).write(to: badFile)

        let badSource = ClaudeCodeSource(rootDirectory: tempDir, fiveHourTokenBudget: 0)
        let badUsage = await badSource.load(since: Date().addingTimeInterval(-3600), now: Date())
        #expect(badUsage.isInstalled == true)
        #expect(badUsage.malformedLineCount == 2)
        #expect(badUsage.formatWarning != nil)
        #expect(badUsage.rateLimits.isEmpty)
    }
}
