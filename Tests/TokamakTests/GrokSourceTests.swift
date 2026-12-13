import Foundation
import SQLite3
import Testing
@testable import TokamakCore

@Suite("GrokSourceTests")
struct GrokSourceTests {
    private static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-grok-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    private static func createAgentHostSQLite(
        at dbURL: URL,
        tableName: String,
        rows: [(key: String, value: String)]
    ) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(
            dbURL.path(percentEncoded: false),
            &db,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        ) == SQLITE_OK, let db else {
            throw NSError(domain: "GrokSourceTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to open test SQLite DB"])
        }
        defer { sqlite3_close(db) }

        let createSQL = "CREATE TABLE \"\(tableName)\" (key TEXT PRIMARY KEY, value TEXT)"
        guard sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "GrokSourceTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create table"])
        }

        let insertSQL = "INSERT INTO \"\(tableName)\" (key, value) VALUES (?, ?)"
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw NSError(domain: "GrokSourceTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to prepare insert"])
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, row.key, -1, transient)
            sqlite3_bind_text(stmt, 2, row.value, -1, transient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw NSError(domain: "GrokSourceTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to insert row"])
            }
        }
    }

    @Test("Parses fixture JSONL, URL-encoded project dir, cached non-double-counting, dedup, and 7d daily totals")
    func parsesJSONLFixture() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let encodedProjectDir = tempDir
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent("%2FUsers%2Fdev%2Ftokamak", isDirectory: true)
        try FileManager.default.createDirectory(at: encodedProjectDir, withIntermediateDirectories: true)

        let fixtureURL = try #require(Bundle.module.url(forResource: "grok_sample", withExtension: "jsonl", subdirectory: "Fixtures"))
        let destURL = encodedProjectDir.appendingPathComponent("transcript.jsonl")
        try FileManager.default.copyItem(at: fixtureURL, to: destURL)

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 20, minute: 0))!
        try Self.setModificationDate(now, for: destURL)
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let source = GrokSource(rootDirectory: tempDir, calendar: cal)
        let usage = await source.load(since: todayStart, now: now)

        #expect(usage.agent == .grok)
        #expect(usage.isInstalled == true)
        #expect(usage.malformedLineCount == 1)
        #expect(usage.formatWarning == nil)

        // Cached tokens are subtracted from prompt_tokens/input_tokens so they are never double-counted.
        #expect(usage.tokens.inputTokens == 1200)
        #expect(usage.tokens.outputTokens == 500)
        #expect(usage.tokens.cacheCreationTokens == 0)
        #expect(usage.tokens.cacheReadTokens == 600)
        #expect(usage.tokens.totalTokens == 2300)
        #expect(usage.sessionCount == 2)

        #expect(usage.topProjects.count == 2)
        #expect(usage.topProjects[0].name == "tokamak")
        #expect(usage.topProjects[0].tokens.totalTokens == 1300)
        #expect(usage.topProjects[0].sessionCount == 1)
        #expect(usage.topProjects[1].name == "plasma")
        #expect(usage.topProjects[1].tokens.totalTokens == 1000)

        #expect(usage.topModels.count == 2)
        #expect(usage.topModels[0].model == "grok-3")
        #expect(usage.topModels[0].tokens.totalTokens == 1300)
        #expect(usage.topModels[1].model == "grok-code-fast-1")
        #expect(usage.topModels[1].tokens.totalTokens == 1000)

        #expect(usage.dailyTotals.count == 2)
        #expect(usage.dailyTotals[0].tokens.totalTokens == 2500)
        #expect(usage.dailyTotals[1].tokens.totalTokens == 2300)

        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: cal)
        let weekUsage = await source.load(since: sevenDayStart, now: now)
        #expect(weekUsage.tokens.totalTokens == 4800)
        #expect(weekUsage.sessionCount == 3)
    }

    @Test("Supports incremental JSONL append and defers incomplete trailing JSON line")
    func incrementalJSONLAppend() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sessionDir = tempDir
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent("tokamak", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let logFile = sessionDir.appendingPathComponent("run.jsonl")

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)

        let line1 = #"{"timestamp":"2026-12-13T10:00:00Z","session_id":"s1","id":"r1","model":"grok-3","usage":{"prompt_tokens":500,"completion_tokens":100,"cached_tokens":200}}"# + "\n"
        try Data(line1.utf8).write(to: logFile)
        try Self.setModificationDate(now, for: logFile)

        let source = GrokSource(rootDirectory: tempDir, calendar: cal)
        let first = await source.load(since: todayStart, now: now)
        #expect(first.tokens.inputTokens == 300)
        #expect(first.tokens.cacheReadTokens == 200)
        #expect(first.tokens.outputTokens == 100)
        #expect(first.tokens.totalTokens == 600)
        #expect(first.malformedLineCount == 0)

        // Append incomplete JSON without closing brace/newline
        let partial = #"{"timestamp":"2026-12-13T10:05:00Z","session_id":"s1","id":"r2","model":"grok-3","usage":{"prompt_tokens":400,"completion_tokens":50}"#
        let handle = try FileHandle(forWritingTo: logFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(partial.utf8))
        try handle.close()
        try Self.setModificationDate(now.addingTimeInterval(2), for: logFile)

        let duringPartial = await source.load(since: todayStart, now: now)
        #expect(duringPartial.tokens.totalTokens == 600)
        #expect(duringPartial.malformedLineCount == 0)

        // Finish writing the JSON line
        let handle2 = try FileHandle(forWritingTo: logFile)
        try handle2.seekToEnd()
        try handle2.write(contentsOf: Data("}\n".utf8))
        try handle2.close()
        try Self.setModificationDate(now.addingTimeInterval(4), for: logFile)

        let afterComplete = await source.load(since: todayStart, now: now)
        #expect(afterComplete.tokens.totalTokens == 1050)
        #expect(afterComplete.malformedLineCount == 0)
    }

    @Test("Parses agent-host meta.json, grok-session-model, and read-only session.sqlite (with and without token blobs)")
    func parsesAgentHostSessionsAndSQLite() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 18, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)
        let todayMs = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 14, minute: 0))!.timeIntervalSince1970 * 1000)
        let oldDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10, minute: 0))!
        let oldMs = Int64(oldDate.timeIntervalSince1970 * 1000)

        let agentHostSessions = tempDir.appendingPathComponent("agent-host/sessions", isDirectory: true)

        // Session A: has meta.json, grok-session-model, and cursorDiskKV SQLite usage blobs
        let sessionA = agentHostSessions.appendingPathComponent("uuid-session-a", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionA, withIntermediateDirectories: true)

        let metaA = """
        {"sessionId":"ah-sess-a","createdAtMs":\(todayMs),"workspacePaths":["/Users/dev/tokamak"]}
        """
        try Data(metaA.utf8).write(to: sessionA.appendingPathComponent("meta.json"))
        try Data("grok-3-mini\n".utf8).write(to: sessionA.appendingPathComponent("grok-session-model"))

        let dbA = sessionA.appendingPathComponent("session.sqlite")
        try Self.createAgentHostSQLite(
            at: dbA,
            tableName: "cursorDiskKV",
            rows: [
                ("turn:1", #"{"id":"kv-1","model":"grok-3","content":"ignored prompt text","usage":{"prompt_tokens":900,"completion_tokens":150,"cached_tokens":300}}"#),
                ("turn:2", #"{"response":{"id":"kv-2","usage":{"input_tokens":500,"output_tokens":100,"cache_read_input_tokens":200}}}"#),
                ("turn:3", #"{"id":"kv-3","completion_tokens":40}"#),
                ("unrelated:state", #"{"theme":"dark","sidebarOpen":true}"#)
            ]
        )
        try Self.setModificationDate(now, for: dbA)

        // Session B: metadata + model only (no token blobs yet in session.sqlite), within today's range
        let sessionB = agentHostSessions.appendingPathComponent("uuid-session-b", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionB, withIntermediateDirectories: true)

        let metaB = """
        {"sessionId":"ah-sess-b","createdAtMs":\(todayMs + 60_000),"workspacePaths":["/Users/dev/reactor"]}
        """
        try Data(metaB.utf8).write(to: sessionB.appendingPathComponent("meta.json"))
        try Data("grok-code-fast-1".utf8).write(to: sessionB.appendingPathComponent("grok-session-model"))

        let dbB = sessionB.appendingPathComponent("session.sqlite")
        try Self.createAgentHostSQLite(
            at: dbB,
            tableName: "ItemTable",
            rows: [("ui.layout", #"{"pane":"editor"}"#)]
        )
        try Self.setModificationDate(now, for: dbB)

        // Session C: old session outside today's range (should not appear in Today stats)
        let sessionC = agentHostSessions.appendingPathComponent("uuid-session-c", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionC, withIntermediateDirectories: true)
        let metaC = """
        {"sessionId":"ah-sess-c","createdAtMs":\(oldMs),"workspacePaths":["/Users/dev/legacy"]}
        """
        let metaCURL = sessionC.appendingPathComponent("meta.json")
        try Data(metaC.utf8).write(to: metaCURL)
        try Self.setModificationDate(oldDate, for: metaCURL)
        try Self.setModificationDate(oldDate, for: sessionC)

        let source = GrokSource(rootDirectory: tempDir, calendar: cal)
        let usage = await source.load(since: todayStart, now: now)

        #expect(usage.isInstalled == true)
        #expect(usage.hasActivity == true)
        #expect(usage.malformedLineCount == 0)
        #expect(usage.formatWarning == nil)

        // kv-1: input=600, cacheRead=300, output=150 (total=1050)
        // kv-2: input=500, cacheRead=200, output=100 (total=800)
        // kv-3: completion-only, output=40
        #expect(usage.tokens.inputTokens == 1100)
        #expect(usage.tokens.outputTokens == 290)
        #expect(usage.tokens.cacheReadTokens == 500)
        #expect(usage.tokens.totalTokens == 1890)

        // Both Session A and metadata-only Session B count!
        #expect(usage.sessionCount == 2)
        #expect(usage.topProjects.map(\.name).contains("tokamak"))
        #expect(usage.topProjects.map(\.name).contains("reactor"))
        #expect(!usage.topProjects.map(\.name).contains("legacy"))

        // Models include grok-3 (kv-1), grok-3-mini (kv-2 fallback from grok-session-model), and grok-code-fast-1 (Session B)
        let modelNames = Set(usage.topModels.map(\.model))
        #expect(modelNames.contains("grok-3"))
        #expect(modelNames.contains("grok-3-mini"))
        #expect(modelNames.contains("grok-code-fast-1"))

        // Strictly read-only verification: no -wal or -shm files were created next to session.sqlite
        #expect(!FileManager.default.fileExists(atPath: dbA.path(percentEncoded: false) + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: dbA.path(percentEncoded: false) + "-shm"))
    }

    @Test("Handles missing directory and emits soft formatWarning when all lines are malformed")
    func missingDirectoryAndMalformedWarning() async throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-grok-missing-\(UUID().uuidString)", isDirectory: true)
        let missingSource = GrokSource(rootDirectory: missingDir, calendar: Self.utcCalendar())
        #expect(missingSource.isInstalled() == false)
        let emptyUsage = await missingSource.load(since: Date().addingTimeInterval(-3600), now: Date())
        #expect(emptyUsage.isInstalled == false)
        #expect(emptyUsage.tokens == .zero)

        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let sessionsDir = tempDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        let brokenFile = sessionsDir.appendingPathComponent("broken.jsonl")
        try Data("not json 1\nnot json 2\n".utf8).write(to: brokenFile)

        let now = Date()
        try Self.setModificationDate(now, for: brokenFile)
        let brokenSource = GrokSource(rootDirectory: tempDir, calendar: Self.utcCalendar())
        let brokenUsage = await brokenSource.load(since: now.addingTimeInterval(-3600), now: now)

        #expect(brokenUsage.isInstalled == true)
        #expect(brokenUsage.tokens == .zero)
        #expect(brokenUsage.malformedLineCount == 2)
        #expect(brokenUsage.formatWarning != nil)
    }

    @Test("Reads WAL-mode agent-host SQLite from chmod 555 read-only directory with special path characters without creating -shm, and isolates Today -> 30d -> Today")
    func walReadOnlySpecialPathAndRangeIsolation() async throws {
        let tempDir = try Self.makeTempDir()
        // Ensure permissions are restored before cleanup
        let specialDir = tempDir.appendingPathComponent("agent-host/sessions/sess #1?%20 dir", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: specialDir.path(percentEncoded: false))
            try? FileManager.default.removeItem(at: tempDir)
        }
        try FileManager.default.createDirectory(at: specialDir, withIntermediateDirectories: true)

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))!
        let oldDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 0))!
        let createdMs = Int64(now.addingTimeInterval(-600).timeIntervalSince1970 * 1000)

        let metaURL = specialDir.appendingPathComponent("meta.json")
        try Data(#"{"sessionId":"wal-sess","createdAtMs":\#(createdMs),"workspacePaths":["/Users/dev/tokamak"]}"#.utf8).write(to: metaURL)
        try Self.setModificationDate(now, for: metaURL)

        let dbURL = specialDir.appendingPathComponent("session.sqlite")
        // Create WAL-mode SQLite DB with an uncheckpointed WAL row and remove -shm
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path(percentEncoded: false), &db) == SQLITE_OK)
        let conn = try #require(db)
        #expect(sqlite3_exec(conn, "PRAGMA journal_mode=WAL;", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(conn, "CREATE TABLE cursorDiskKV (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB);", nil, nil, nil) == SQLITE_OK)
        let blob = #"{"id":"wal-1","timestamp":"2026-12-13T14:50:00Z","model":"grok-4.7","usage":{"prompt_tokens":500,"completion_tokens":120,"cached_tokens":100}}"#
        let insertSQL = "INSERT INTO cursorDiskKV (key, value) VALUES ('agentKv:blob:wal1', '\(blob)');"
        #expect(sqlite3_exec(conn, insertSQL, nil, nil, nil) == SQLITE_OK)
        // Disable auto-checkpoint on close by keeping WAL file populated via copy before closing, or checkpoint=PASSIVE off
        let walPath = dbURL.path(percentEncoded: false) + "-wal"
        let walData = try Data(contentsOf: URL(fileURLWithPath: walPath))
        let dbSnapshot = try Data(contentsOf: dbURL)
        sqlite3_close_v2(conn)
        // Write back the exact uncheckpointed db + wal WITHOUT any -shm file
        try dbSnapshot.write(to: dbURL)
        try walData.write(to: URL(fileURLWithPath: walPath))
        try? FileManager.default.removeItem(atPath: dbURL.path(percentEncoded: false) + "-shm")
        try Self.setModificationDate(now, for: dbURL)
        try Self.setModificationDate(now, for: URL(fileURLWithPath: walPath))

        // Lock directory strictly read-only (chmod 555)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: specialDir.path(percentEncoded: false))

        // Also add an old 20-day JSONL file with malformed line to verify Today -> 30d -> Today isolation
        let sessionsDir = tempDir.appendingPathComponent("sessions/proj", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let oldJSONL = sessionsDir.appendingPathComponent("old.jsonl")
        try Data("old-malformed-line\n".utf8).write(to: oldJSONL)
        try Self.setModificationDate(oldDate, for: oldJSONL)

        let source = GrokSource(rootDirectory: tempDir, calendar: cal)
        let todayUsage = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(todayUsage.tokens.totalTokens == 620)
        #expect(todayUsage.tokens.inputTokens == 400)
        #expect(todayUsage.tokens.cacheReadTokens == 100)
        #expect(todayUsage.tokens.outputTokens == 120)
        #expect(todayUsage.malformedLineCount == 0)
        // Strictly read-only: NO -shm created in the chmod 555 source directory!
        #expect(!FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-shm"))

        let thirtyDayUsage = await source.load(since: UsageRange.thirtyDays.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(thirtyDayUsage.malformedLineCount == 1)

        let todayAfterShrink = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(todayAfterShrink.malformedLineCount == 0)
        #expect(todayAfterShrink.tokens.totalTokens == 620)
    }
}
