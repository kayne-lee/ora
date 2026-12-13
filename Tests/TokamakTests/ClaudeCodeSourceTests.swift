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

    private static func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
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
        try Self.setModificationDate(now, for: destURL)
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

        let window = try #require(usage.rateLimits.first)
        #expect(abs(window.usedPercent - 57.5) < 0.001)
        #expect(window.isEstimated == true)
        #expect(window.resetsAt != nil)

        #expect(usage.dailyTotals.count == 2)
        #expect(usage.dailyTotals[0].tokens.totalTokens == 6000)
        #expect(usage.dailyTotals[1].tokens.totalTokens == 5750)

        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: cal)
        let weekUsage = await source.load(since: sevenDayStart, now: now)
        #expect(weekUsage.tokens.totalTokens == 11_750)
        #expect(weekUsage.sessionCount == 3)
    }

    @Test("Defers incomplete JSON ending on nested closing brace, handles same-size replacement, truncation to 0, and deletion")
    func incrementalNestedBraceReplacementAndDeletion() async throws {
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
        try Self.setModificationDate(now, for: logFile)

        let source = ClaudeCodeSource(rootDirectory: tempDir, fiveHourTokenBudget: 1000, calendar: cal)
        let first = await source.load(since: todayStart, now: now)
        #expect(first.tokens.totalTokens == 150)
        #expect(first.malformedLineCount == 0)

        // Append an incomplete JSON line that ends on a nested '}' (missing outer '}\n')
        let partialNestedBrace = #"{"timestamp":"2026-12-13T10:05:00Z","sessionId":"s1","message":{"id":"m2","model":"claude-opus-5-5","usage":{"input_tokens":200,"output_tokens":100}}"#
        let handle = try FileHandle(forWritingTo: logFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(partialNestedBrace.utf8))
        try handle.close()
        try Self.setModificationDate(now.addingTimeInterval(1), for: logFile)

        let duringPartial = await source.load(since: todayStart, now: now)
        #expect(duringPartial.tokens.totalTokens == 150)
        #expect(duringPartial.malformedLineCount == 0)

        // Complete the outer brace and newline
        let handle2 = try FileHandle(forWritingTo: logFile)
        try handle2.seekToEnd()
        try handle2.write(contentsOf: Data("}\n".utf8))
        try handle2.close()
        try Self.setModificationDate(now.addingTimeInterval(2), for: logFile)

        let afterComplete = await source.load(since: todayStart, now: now)
        #expect(afterComplete.tokens.totalTokens == 450)
        #expect(afterComplete.malformedLineCount == 0)

        // Atomic replacement with exact same byte length and identical mtime (different inode!)
        let sameLenA = #"{"timestamp":"2026-12-13T11:00:00Z","sessionId":"s2","message":{"id":"m3","model":"claude-opus-5-5","usage":{"input_tokens":100,"output_tokens":20}}}"# + "\n"
        let sameLenB = #"{"timestamp":"2026-12-13T11:00:00Z","sessionId":"s2","message":{"id":"m4","model":"claude-opus-5-5","usage":{"input_tokens":700,"output_tokens":20}}}"# + "\n"
        #expect(sameLenA.utf8.count == sameLenB.utf8.count)

        try Data(sameLenA.utf8).write(to: logFile, options: .atomic)
        try Self.setModificationDate(now.addingTimeInterval(3), for: logFile)
        let loadA = await source.load(since: todayStart, now: now)
        #expect(loadA.tokens.totalTokens == 120)

        try Data(sameLenB.utf8).write(to: logFile, options: .atomic)
        try Self.setModificationDate(now.addingTimeInterval(3), for: logFile)
        let loadB = await source.load(since: todayStart, now: now)
        #expect(loadB.tokens.totalTokens == 720)

        // Truncate to 0 bytes
        try Data().write(to: logFile)
        try Self.setModificationDate(now.addingTimeInterval(4), for: logFile)
        let afterEmpty = await source.load(since: todayStart, now: now)
        #expect(afterEmpty.tokens.totalTokens == 0)
        #expect(afterEmpty.sessionCount == 0)

        // Delete file completely
        try Data(sameLenB.utf8).write(to: logFile)
        try Self.setModificationDate(now.addingTimeInterval(5), for: logFile)
        _ = await source.load(since: todayStart, now: now)
        try FileManager.default.removeItem(at: logFile)
        let afterDelete = await source.load(since: todayStart, now: now)
        #expect(afterDelete.tokens.totalTokens == 0)
        #expect(afterDelete.sessionCount == 0)
    }

    @Test("Range transition Today -> 30d -> Today isolates out-of-window malformed lines and format warnings")
    func rangeTransitionIsolation() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))!
        let oldDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 0))!

        let oldFile = tempDir.appendingPathComponent("old.jsonl")
        let oldContent = """
        bad-old-json-line
        {"timestamp":"2026-11-25T10:00:00Z","sessionId":"s-old","message":{"id":"m-old","model":"claude-opus-5-5","usage":{"input_tokens":500,"output_tokens":100}}}
        """ + "\n"
        try Data(oldContent.utf8).write(to: oldFile)
        try Self.setModificationDate(oldDate, for: oldFile)

        let todayFile = tempDir.appendingPathComponent("today.jsonl")
        try Data("bad-today-line\n".utf8).write(to: todayFile)
        try Self.setModificationDate(now, for: todayFile)

        let source = ClaudeCodeSource(rootDirectory: tempDir, calendar: cal)

        let todayFirst = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(todayFirst.malformedLineCount == 1)
        #expect(todayFirst.formatWarning != nil)

        let thirtyDays = await source.load(since: UsageRange.thirtyDays.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(thirtyDays.tokens.totalTokens == 600)
        #expect(thirtyDays.malformedLineCount == 2)
        #expect(thirtyDays.formatWarning == nil)

        // Shrinking back to Today must match the initial Today result (no stale old-file leakage)
        let todayAfterShrink = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(todayAfterShrink.tokens.totalTokens == 0)
        #expect(todayAfterShrink.malformedLineCount == 1)
        #expect(todayAfterShrink.formatWarning != nil)
    }

    @Test("Handles cross-file deduplication and midnight-crossing 5-hour rolling window")
    func crossFileDedupAndMidnightRollingWindow() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        // 01:00 UTC on Dec 13 -> 5h window starts at 20:00 UTC on Dec 12 (crosses midnight!)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 1, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let fileA = tempDir.appendingPathComponent("a.jsonl")
        let fileB = tempDir.appendingPathComponent("b.jsonl")

        let contentA = #"{"timestamp":"2026-12-12T22:00:00Z","sessionId":"s-prev","message":{"id":"shared-1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":100}}}"# + "\n"
        let contentB = #"{"timestamp":"2026-12-12T22:00:05Z","sessionId":"s-prev","message":{"id":"shared-1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":400}}}"# + "\n"
            + #"{"timestamp":"2026-12-13T00:30:00Z","sessionId":"s-today","message":{"id":"today-1","model":"claude-opus-5-5","usage":{"input_tokens":500,"output_tokens":100}}}"# + "\n"

        try Data(contentA.utf8).write(to: fileA)
        try Data(contentB.utf8).write(to: fileB)
        try Self.setModificationDate(now, for: fileA)
        try Self.setModificationDate(now, for: fileB)

        let source = ClaudeCodeSource(rootDirectory: tempDir, fiveHourTokenBudget: 4_000, calendar: cal)
        let usage = await source.load(since: todayStart, now: now)

        // Today range only includes today-1 (600 tokens)
        #expect(usage.tokens.totalTokens == 600)
        // 5h rolling window includes deduplicated shared-1 (1400) + today-1 (600) = 2000 / 4000 = 50%
        let window = try #require(usage.rateLimits.first)
        #expect(abs(window.usedPercent - 50.0) < 0.001)
    }

    @Test("IncrementalLineReader handles multi-byte UTF-8 split across 64KB chunk boundary")
    func multiByteUTF8AcrossChunkBoundary() throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("large-utf8.jsonl")
        // Place a 4-byte emoji (🚀) right across the 65536-byte boundary
        let padding = String(repeating: "a", count: IncrementalLineReader.chunkSize - 2)
        let bigLine = padding + "🚀tail"
        try Data((bigLine + "\nsecond\n").utf8).write(to: fileURL)

        let result = try IncrementalLineReader.readNewLines(from: fileURL, startingAt: 0)
        #expect(result.lines.count == 2)
        #expect(result.lines[0] == bigLine)
        #expect(result.lines[1] == "second")
    }

    @Test("TimestampParser supports fractional seconds, microseconds, and numeric timezone offsets")
    func timestampParserFormats() {
        #expect(TimestampParser.parseISO8601("2026-12-13T18:00:00Z") != nil)
        #expect(TimestampParser.parseISO8601("2026-12-13T18:00:00.123Z") != nil)
        #expect(TimestampParser.parseISO8601("2026-12-13T18:00:00.123456Z") != nil)
        #expect(TimestampParser.parseISO8601("2026-12-13T13:00:00-05:00") != nil)
        #expect(TimestampParser.parseISO8601("2026-12-14T03:00:00.500+09:00") != nil)
        #expect(TimestampParser.parseISO8601("not-a-timestamp") == nil)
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
        let now = Date()
        let badFile = tempDir.appendingPathComponent("broken.jsonl")
        try Data("not-json-1\nnot-json-2\n".utf8).write(to: badFile)
        try Self.setModificationDate(now, for: badFile)

        let badSource = ClaudeCodeSource(rootDirectory: tempDir, fiveHourTokenBudget: 0)
        let badUsage = await badSource.load(since: now.addingTimeInterval(-3600), now: now)
        #expect(badUsage.isInstalled == true)
        #expect(badUsage.malformedLineCount == 2)
        #expect(badUsage.formatWarning != nil)
        #expect(badUsage.rateLimits.isEmpty)
        #expect(badUsage.topProjects.isEmpty)
    }
}
