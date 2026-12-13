import Foundation
import Testing
@testable import TokamakCore

@Suite("GeminiSourceTests")
struct GeminiSourceTests {
    private static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-gemini-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    @Test("Parses fixture session JSON, avoids double-counting cached tokens, deduplicates message IDs, and groups models & projects")
    func parsesFixtureSessionJSON() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let chatsDir = tempDir
            .appendingPathComponent("tokamak", isDirectory: true)
            .appendingPathComponent("chats", isDirectory: true)
        try FileManager.default.createDirectory(at: chatsDir, withIntermediateDirectories: true)

        let fixtureURL = try #require(Bundle.module.url(forResource: "gemini_sample", withExtension: "json", subdirectory: "Fixtures"))
        let destURL = chatsDir.appendingPathComponent("session-2026-12-13.json")
        try FileManager.default.copyItem(at: fixtureURL, to: destURL)

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 20, minute: 0))!
        try Self.setModificationDate(now, for: destURL)
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let source = GeminiSource(rootDirectory: tempDir, calendar: cal)
        let usage = await source.load(since: todayStart, now: now)

        #expect(usage.agent == .gemini)
        #expect(usage.isInstalled == true)
        #expect(usage.malformedLineCount == 0)
        #expect(usage.formatWarning == nil)
        #expect(usage.rateLimits.isEmpty)

        // g-1 deduplicated to final: input 2000 - cached 800 = 1200, output = 300 + 150 + 50 = 500, cacheRead = 800 (2500 total)
        // g-2: input 1000 - cached 400 = 600, output = 200, cacheRead = 400 (1200 total)
        #expect(usage.tokens.inputTokens == 1800)
        #expect(usage.tokens.outputTokens == 700)
        #expect(usage.tokens.cacheCreationTokens == 0)
        #expect(usage.tokens.cacheReadTokens == 1200)
        #expect(usage.tokens.totalTokens == 3700)
        #expect(usage.sessionCount == 1)

        #expect(usage.topProjects.count == 1)
        #expect(usage.topProjects[0].name == "tokamak")
        #expect(usage.topProjects[0].sessionCount == 1)
        #expect(usage.topProjects[0].tokens.totalTokens == 3700)

        #expect(usage.topModels.count == 2)
        #expect(usage.topModels[0].model == "gemini-2.5-pro")
        #expect(usage.topModels[0].tokens.totalTokens == 2500)
        #expect(usage.topModels[0].messageCount == 1)
        #expect(usage.topModels[1].model == "gemini-2.5-flash")
        #expect(usage.topModels[1].tokens.totalTokens == 1200)
        #expect(usage.topModels[1].messageCount == 1)

        #expect(usage.dailyTotals.count == 1)
        #expect(usage.dailyTotals[0].tokens.totalTokens == 3700)
    }

    @Test("Supports usageMetadata fallback schema and JSONL chat files with incremental appends")
    func usageMetadataFallbackAndJSONL() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let chatsDir = tempDir.appendingPathComponent("chats", isDirectory: true)
        try FileManager.default.createDirectory(at: chatsDir, withIntermediateDirectories: true)

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        // Session JSON using usageMetadata fallback fields
        let jsonFile = chatsDir.appendingPathComponent("metadata-session.json")
        let jsonContent = """
        {
          "sessionId": "meta-sess-1",
          "projectHash": "proj-alpha",
          "startTime": "2026-12-13T10:00:00Z",
          "lastUpdated": "2026-12-13T10:05:00Z",
          "messages": [
            {
              "id": "m-meta-1",
              "timestamp": "2026-12-13T10:02:00Z",
              "type": "assistant",
              "model": "gemini-2.5-pro",
              "usageMetadata": {
                "promptTokenCount": 1500,
                "candidatesTokenCount": 300,
                "cachedContentTokenCount": 500,
                "thoughtsTokenCount": 100
              }
            }
          ]
        }
        """
        try Data(jsonContent.utf8).write(to: jsonFile)
        try Self.setModificationDate(now, for: jsonFile)

        // JSONL file with per-message records
        let jsonlFile = chatsDir.appendingPathComponent("stream.jsonl")
        let line1 = #"{"id":"jl-1","sessionId":"jsonl-sess","projectHash":"proj-beta","timestamp":"2026-12-13T11:00:00Z","type":"gemini","model":"gemini-2.5-flash","tokens":{"input":800,"output":120,"cached":200,"thoughts":30,"tool":10}}"# + "\n"
        try Data(line1.utf8).write(to: jsonlFile)
        try Self.setModificationDate(now, for: jsonlFile)

        let source = GeminiSource(rootDirectory: tempDir, calendar: cal)
        let first = await source.load(since: todayStart, now: now)

        #expect(first.malformedLineCount == 0)
        #expect(first.formatWarning == nil)
        #expect(first.sessionCount == 2)
        // meta-sess-1: input 1000, output 400, cacheRead 500 (1900 total)
        // jsonl-sess line1: input 600, output 160, cacheRead 200 (960 total)
        #expect(first.tokens.inputTokens == 1600)
        #expect(first.tokens.outputTokens == 560)
        #expect(first.tokens.cacheReadTokens == 700)
        #expect(first.tokens.totalTokens == 2860)

        // Append a second JSONL record using snake_case usage_metadata AND snake_case inner keys
        let line2 = #"{"id":"jl-2","sessionId":"jsonl-sess","projectHash":"proj-beta","timestamp":"2026-12-13T11:05:00Z","role":"model","model":"gemini-2.5-flash","usage_metadata":{"prompt_token_count":500,"candidates_token_count":100,"cached_content_token_count":100,"thoughts_token_count":40}}"# + "\n"
        let handle = try FileHandle(forWritingTo: jsonlFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line2.utf8))
        try handle.close()
        try Self.setModificationDate(now.addingTimeInterval(5), for: jsonlFile)

        let second = await source.load(since: todayStart, now: now)
        // line2 adds: nonCachedInput=400, cacheRead=100, output=140 -> total +640 (3500)
        #expect(second.tokens.inputTokens == 2000)
        #expect(second.tokens.outputTokens == 700)
        #expect(second.tokens.cacheReadTokens == 800)
        #expect(second.tokens.totalTokens == 3500)
        #expect(second.sessionCount == 2)
        #expect(second.topProjects.map(\.name) == ["proj-alpha", "proj-beta"])
    }

    @Test("Emits soft format warning for unreadable JSON and recovers partial valid messages")
    func malformedJSONSoftWarningAndPartialRecovery() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let brokenFile = tempDir.appendingPathComponent("broken.json")
        try Data("{not valid json at all".utf8).write(to: brokenFile)
        try Self.setModificationDate(now, for: brokenFile)

        let source = GeminiSource(rootDirectory: tempDir, calendar: cal)
        let brokenUsage = await source.load(since: todayStart, now: now)

        #expect(brokenUsage.isInstalled == true)
        #expect(brokenUsage.tokens == .zero)
        #expect(brokenUsage.malformedLineCount == 1)
        #expect(brokenUsage.formatWarning != nil)

        // Add a session JSON with 1 valid message and 1 corrupted message entry
        let mixedFile = tempDir.appendingPathComponent("mixed.json")
        let mixedContent = """
        {
          "sessionId": "mixed-sess",
          "messages": [
            {
              "id": "bad-entry",
              "timestamp": "2026-12-13T11:00:00Z",
              "type": "gemini",
              "tokens": "unexpected-string"
            },
            {
              "id": "good-entry",
              "timestamp": "2026-12-13T11:01:00Z",
              "type": "gemini",
              "model": "gemini-2.5-pro",
              "tokens": { "input": 300, "output": 100 }
            }
          ]
        }
        """
        try Data(mixedContent.utf8).write(to: mixedFile)
        try Self.setModificationDate(now, for: mixedFile)

        let mixedUsage = await source.load(since: todayStart, now: now)
        #expect(mixedUsage.tokens.totalTokens == 400)
        #expect(mixedUsage.malformedLineCount == 2)
        #expect(mixedUsage.formatWarning == nil)
    }

    @Test("Handles missing directory gracefully")
    func missingDirectoryReturnsNotInstalled() async {
        let missingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-gemini-missing-\(UUID().uuidString)", isDirectory: true)
        let source = GeminiSource(rootDirectory: missingDir)
        let now = Date()
        let usage = await source.load(since: now.addingTimeInterval(-3600), now: now)

        #expect(usage.agent == .gemini)
        #expect(usage.isInstalled == false)
        #expect(usage.tokens == .zero)
        #expect(usage.sessionCount == 0)
        #expect(usage.formatWarning == nil)
    }

    @Test("Handles file update, atomic same-size replacement, and deletion")
    func fileUpdateAtomicReplacementAndDeletion() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let chatsDir = tempDir.appendingPathComponent("proj-x/chats", isDirectory: true)
        try FileManager.default.createDirectory(at: chatsDir, withIntermediateDirectories: true)
        let sessionFile = chatsDir.appendingPathComponent("session.json")

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 16, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let payloadA = #"{"sessionId":"s1","messages":[{"id":"m1","timestamp":"2026-12-13T14:00:00Z","type":"gemini","model":"gemini-2.5-pro","tokens":{"input":100,"output":50}}]}"#
        let payloadB = #"{"sessionId":"s1","messages":[{"id":"m1","timestamp":"2026-12-13T14:00:00Z","type":"gemini","model":"gemini-2.5-pro","tokens":{"input":700,"output":50}}]}"#
        #expect(payloadA.utf8.count == payloadB.utf8.count)

        try Data(payloadA.utf8).write(to: sessionFile, options: .atomic)
        try Self.setModificationDate(now, for: sessionFile)

        let source = GeminiSource(rootDirectory: tempDir, calendar: cal)
        let loadA = await source.load(since: todayStart, now: now)
        #expect(loadA.tokens.totalTokens == 150)

        // Atomic same-size replacement with identical mtime (inode changes)
        try Data(payloadB.utf8).write(to: sessionFile, options: .atomic)
        try Self.setModificationDate(now, for: sessionFile)

        let loadB = await source.load(since: todayStart, now: now)
        #expect(loadB.tokens.totalTokens == 750)

        // Update with additional message and newer mtime
        let payloadC = #"{"sessionId":"s1","messages":[{"id":"m1","timestamp":"2026-12-13T14:00:00Z","type":"gemini","model":"gemini-2.5-pro","tokens":{"input":700,"output":50}},{"id":"m2","timestamp":"2026-12-13T14:30:00Z","type":"gemini","model":"gemini-2.5-pro","tokens":{"input":200,"output":50}}]}"#
        try Data(payloadC.utf8).write(to: sessionFile)
        try Self.setModificationDate(now.addingTimeInterval(10), for: sessionFile)

        let loadC = await source.load(since: todayStart, now: now)
        #expect(loadC.tokens.totalTokens == 1000)

        // Delete file completely
        try FileManager.default.removeItem(at: sessionFile)
        let afterDelete = await source.load(since: todayStart, now: now)
        #expect(afterDelete.tokens == .zero)
        #expect(afterDelete.sessionCount == 0)
        #expect(afterDelete.topProjects.isEmpty)
        #expect(afterDelete.topModels.isEmpty)
    }

    @Test("Filters Today vs 7d vs 30d ranges and isolates out-of-window files when shrinking 30d -> Today")
    func rangeFilteringAndTransitionIsolation() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 18, minute: 0))!
        let threeDaysAgo = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12, minute: 0))!
        let eighteenDaysAgo = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 0))!

        // 1) Today vs 7d filtering test
        let todayFile = tempDir.appendingPathComponent("today.json")
        let todayJSON = #"{"sessionId":"s-today","messages":[{"id":"m-today","timestamp":"2026-12-13T12:00:00Z","type":"gemini","model":"gemini-2.5-pro","tokens":{"input":500,"output":100}}]}"#
        try Data(todayJSON.utf8).write(to: todayFile)
        try Self.setModificationDate(now, for: todayFile)

        let weekFile = tempDir.appendingPathComponent("week.json")
        let weekJSON = #"{"sessionId":"s-week","messages":[{"id":"m-week","timestamp":"2026-12-10T12:00:00Z","type":"gemini","model":"gemini-2.5-flash","tokens":{"input":1000,"output":200}}]}"#
        try Data(weekJSON.utf8).write(to: weekFile)
        try Self.setModificationDate(threeDaysAgo, for: weekFile)

        let source = GeminiSource(rootDirectory: tempDir, calendar: cal)

        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)
        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: cal)

        let todayUsage = await source.load(since: todayStart, now: now)
        #expect(todayUsage.tokens.totalTokens == 600)
        #expect(todayUsage.sessionCount == 1)
        // dailyTotals always spans at least 7 days for sparkline display
        #expect(todayUsage.dailyTotals.count == 2)
        #expect(todayUsage.dailyTotals[0].tokens.totalTokens == 1200)
        #expect(todayUsage.dailyTotals[1].tokens.totalTokens == 600)

        let weekUsage = await source.load(since: sevenDayStart, now: now)
        #expect(weekUsage.tokens.totalTokens == 1800)
        #expect(weekUsage.sessionCount == 2)

        // 2) Range transition isolation (Today -> 30d -> Today) with malformed files
        let isoDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: isoDir) }

        let oldFile = isoDir.appendingPathComponent("old.jsonl")
        let oldContent = """
        corrupt-old-line
        {"id":"m-old","sessionId":"s-old","timestamp":"2026-11-25T10:00:00Z","type":"gemini","model":"gemini-2.5-pro","tokens":{"input":400,"output":100}}
        """ + "\n"
        try Data(oldContent.utf8).write(to: oldFile)
        try Self.setModificationDate(eighteenDaysAgo, for: oldFile)

        let badTodayFile = isoDir.appendingPathComponent("today-broken.json")
        try Data("{corrupt-today-json".utf8).write(to: badTodayFile)
        try Self.setModificationDate(now, for: badTodayFile)

        let isoSource = GeminiSource(rootDirectory: isoDir, calendar: cal)

        let firstToday = await isoSource.load(since: todayStart, now: now)
        #expect(firstToday.tokens == .zero)
        #expect(firstToday.malformedLineCount == 1)
        #expect(firstToday.formatWarning != nil)

        let thirtyDayStart = UsageRange.thirtyDays.startDate(relativeTo: now, calendar: cal)
        let thirtyDayUsage = await isoSource.load(since: thirtyDayStart, now: now)
        #expect(thirtyDayUsage.tokens.totalTokens == 500)
        #expect(thirtyDayUsage.malformedLineCount == 2)
        #expect(thirtyDayUsage.formatWarning == nil)

        // Shrinking 30d -> Today must NOT leak old file malformed counts or suppress Today's formatWarning
        let shrunkToday = await isoSource.load(since: todayStart, now: now)
        #expect(shrunkToday.tokens == .zero)
        #expect(shrunkToday.malformedLineCount == 1)
        #expect(shrunkToday.formatWarning != nil)
    }
}
