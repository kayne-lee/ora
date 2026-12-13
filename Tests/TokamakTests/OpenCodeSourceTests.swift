import Foundation
import SQLite3
import Testing
@testable import TokamakCore

@Suite("OpenCodeSourceTests")
struct OpenCodeSourceTests {
    private static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-opencode-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    private struct SessionRow {
        let id: String
        let directory: String?
        let title: String?
    }

    private struct MessageRow {
        let id: String
        let sessionId: String
        let timeCreated: Int64
        let data: String
    }

    private static func createOpenCodeDB(
        at dbURL: URL,
        messageTableName: String = "message",
        sessions: [SessionRow],
        messages: [MessageRow]
    ) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(
            dbURL.path(percentEncoded: false),
            &db,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        ) == SQLITE_OK, let db else {
            throw NSError(domain: "OpenCodeSourceTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to open test DB"])
        }
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE session (
            id TEXT PRIMARY KEY,
            directory TEXT,
            title TEXT
        );
        CREATE TABLE "\(messageTableName)" (
            id TEXT,
            session_id TEXT,
            time_created INTEGER,
            data TEXT
        );
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "OpenCodeSourceTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create schema"])
        }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        for session in sessions {
            var stmt: OpaquePointer?
            let sql = "INSERT INTO session (id, directory, title) VALUES (?, ?, ?)"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw NSError(domain: "OpenCodeSourceTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to prepare session insert"])
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, session.id, -1, transient)
            if let dir = session.directory {
                sqlite3_bind_text(stmt, 2, dir, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 2)
            }
            if let title = session.title {
                sqlite3_bind_text(stmt, 3, title, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 3)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw NSError(domain: "OpenCodeSourceTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to insert session"])
            }
        }

        for msg in messages {
            var stmt: OpaquePointer?
            let sql = "INSERT INTO \"\(messageTableName)\" (id, session_id, time_created, data) VALUES (?, ?, ?, ?)"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw NSError(domain: "OpenCodeSourceTests", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to prepare message insert"])
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, msg.id, -1, transient)
            sqlite3_bind_text(stmt, 2, msg.sessionId, -1, transient)
            sqlite3_bind_int64(stmt, 3, msg.timeCreated)
            sqlite3_bind_text(stmt, 4, msg.data, -1, transient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw NSError(domain: "OpenCodeSourceTests", code: 6, userInfo: [NSLocalizedDescriptionKey: "Failed to insert message"])
            }
        }
    }

    @Test("Parses read-only opencode.db SQLite, aggregates tokens, cost, projects, models, daily totals, dedup, and skips malformed rows")
    func parsesSQLitePrimaryDatabase() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 19, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)
        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: cal)

        let todayTs1 = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 11, minute: 0))!.timeIntervalSince1970 * 1000)
        let todayTs2 = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 30))!.timeIntervalSince1970 * 1000)
        let threeDaysAgoTs = Int64(cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12, minute: 0))!.timeIntervalSince1970 * 1000)

        let dbURL = tempDir.appendingPathComponent("opencode.db")
        try Self.createOpenCodeDB(
            at: dbURL,
            sessions: [
                SessionRow(id: "sess-1", directory: "/Users/dev/tokamak", title: "Tokamak Refactor"),
                SessionRow(id: "sess-2", directory: nil, title: "Scratchpad")
            ],
            messages: [
                // User message (must be ignored)
                MessageRow(
                    id: "msg-user-1",
                    sessionId: "sess-1",
                    timeCreated: todayTs1 - 1000,
                    data: #"{"role":"user","text":"secret prompt never read"}"#
                ),
                // Assistant message 1 (today, sess-1, claude-sonnet-4-5)
                MessageRow(
                    id: "msg-1",
                    sessionId: "sess-1",
                    timeCreated: todayTs1,
                    data: """
                    {"role":"assistant","modelID":"claude-sonnet-4-5","providerID":"anthropic","cost":0.125,"time":{"created":\(todayTs1)},"tokens":{"input":1000,"output":250,"reasoning":50,"cache":{"read":400,"write":100}}}
                    """
                ),
                // Duplicate id "msg-1" with lower tokens (must be deduplicated, keeping higher total)
                MessageRow(
                    id: "msg-1",
                    sessionId: "sess-1",
                    timeCreated: todayTs1 - 500,
                    data: """
                    {"role":"assistant","modelID":"claude-sonnet-4-5","providerID":"anthropic","cost":0.05,"time":{"created":\(todayTs1 - 500)},"tokens":{"input":500,"output":100,"reasoning":0,"cache":{"read":0,"write":0}}}
                    """
                ),
                // Assistant message 2 (today, sess-2, gpt-5)
                MessageRow(
                    id: "msg-2",
                    sessionId: "sess-2",
                    timeCreated: todayTs2,
                    data: """
                    {"role":"assistant","modelID":"gpt-5","providerID":"openai","cost":0.075,"time":{"created":\(todayTs2)},"tokens":{"input":600,"output":200,"reasoning":100,"cache":{"read":300,"write":0}}}
                    """
                ),
                // Assistant message 3 (3 days ago, sess-1, for 7d range & sparkline)
                MessageRow(
                    id: "msg-old",
                    sessionId: "sess-1",
                    timeCreated: threeDaysAgoTs,
                    data: """
                    {"role":"assistant","modelID":"claude-sonnet-4-5","providerID":"anthropic","cost":0.30,"time":{"created":\(threeDaysAgoTs)},"tokens":{"input":2000,"output":500,"reasoning":0,"cache":{"read":500,"write":0}}}
                    """
                ),
                // Malformed JSON row (must be counted in malformedLineCount without aborting query)
                MessageRow(
                    id: "msg-bad",
                    sessionId: "sess-1",
                    timeCreated: todayTs2,
                    data: "{not valid json"
                )
            ]
        )

        let source = OpenCodeSource(
            rootDirectory: tempDir,
            fallbackDatabaseURL: nil,
            calendar: cal
        )
        #expect(source.isInstalled() == true)

        let todayUsage = await source.load(since: todayStart, now: now)
        #expect(todayUsage.agent == .opencode)
        #expect(todayUsage.isInstalled == true)
        #expect(todayUsage.malformedLineCount == 1)
        #expect(todayUsage.formatWarning == nil)

        // msg-1: input=1000, output=250+50=300, cacheWrite=100, cacheRead=400 (total=1800), cost=0.125
        // msg-2: input=600, output=200+100=300, cacheWrite=0, cacheRead=300 (total=1200), cost=0.075
        #expect(todayUsage.tokens.inputTokens == 1600)
        #expect(todayUsage.tokens.outputTokens == 600)
        #expect(todayUsage.tokens.cacheCreationTokens == 100)
        #expect(todayUsage.tokens.cacheReadTokens == 700)
        #expect(todayUsage.tokens.totalTokens == 3000)
        #expect(todayUsage.sessionCount == 2)

        let todayCost = try #require(todayUsage.estimatedCostUSD)
        #expect(abs(todayCost - 0.20) < 0.0001)

        #expect(todayUsage.topProjects.count == 2)
        #expect(todayUsage.topProjects[0].name == "tokamak")
        #expect(todayUsage.topProjects[0].tokens.totalTokens == 1800)
        #expect(todayUsage.topProjects[1].name == "Scratchpad")
        #expect(todayUsage.topProjects[1].tokens.totalTokens == 1200)

        #expect(todayUsage.topModels.count == 2)
        #expect(todayUsage.topModels[0].model == "claude-sonnet-4-5")
        #expect(todayUsage.topModels[0].tokens.totalTokens == 1800)
        #expect(todayUsage.topModels[1].model == "gpt-5")
        #expect(todayUsage.topModels[1].tokens.totalTokens == 1200)

        #expect(todayUsage.dailyTotals.count == 2)
        #expect(todayUsage.dailyTotals[0].tokens.totalTokens == 3000)
        #expect(todayUsage.dailyTotals[1].tokens.totalTokens == 3000)

        // 7-day range includes msg-old (+3000 tokens, +0.30 cost)
        let weekUsage = await source.load(since: sevenDayStart, now: now)
        #expect(weekUsage.tokens.totalTokens == 6000)
        let weekCost = try #require(weekUsage.estimatedCostUSD)
        #expect(abs(weekCost - 0.50) < 0.0001)

        // Strictly read-only check: no -wal or -shm files created
        #expect(!FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-shm"))
    }

    @Test("Supports fallbackDatabaseURL when rootDirectory does not exist")
    func fallbackDatabaseURLDetectionAndLoad() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingRoot = tempDir.appendingPathComponent("nonexistent-root", isDirectory: true)
        let fallbackDB = tempDir.appendingPathComponent("fallback-opencode.db")

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 14, minute: 0))!
        let ts = Int64(now.addingTimeInterval(-600).timeIntervalSince1970 * 1000)

        try Self.createOpenCodeDB(
            at: fallbackDB,
            messageTableName: "session_message",
            sessions: [SessionRow(id: "s-fb", directory: "/Users/dev/plasma", title: nil)],
            messages: [
                MessageRow(
                    id: "m-fb",
                    sessionId: "s-fb",
                    timeCreated: ts,
                    data: """
                    {"role":"assistant","modelID":"gemini-2.5-pro","providerID":"google","cost":0.04,"time":{"created":\(ts)},"tokens":{"input":400,"output":100,"reasoning":25,"cache":{"read":50,"write":0}}}
                    """
                )
            ]
        )

        let source = OpenCodeSource(
            rootDirectory: missingRoot,
            fallbackDatabaseURL: fallbackDB,
            calendar: cal
        )
        #expect(source.isInstalled() == true)

        let usage = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(usage.isInstalled == true)
        #expect(usage.tokens.totalTokens == 575)
        #expect(usage.topProjects.first?.name == "plasma")
        #expect(usage.topModels.first?.model == "gemini-2.5-pro")
        #expect(abs((usage.estimatedCostUSD ?? 0) - 0.04) < 0.0001)
    }

    @Test("Falls back to legacy pre-v1.2 flat JSON files with caching and session project resolution")
    func legacyFlatJSONFallback() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 16, minute: 0))!
        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: cal)
        let ts1 = Int64(now.addingTimeInterval(-1800).timeIntervalSince1970 * 1000)
        let ts2 = Int64(now.addingTimeInterval(-900).timeIntervalSince1970 * 1000)

        let sessionDir = tempDir.appendingPathComponent("storage/session/proj-hash", isDirectory: true)
        let messageDir = tempDir.appendingPathComponent("storage/message/ses-legacy-1", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: messageDir, withIntermediateDirectories: true)

        let sessionJSON = #"{"id":"ses-legacy-1","directory":"/Users/dev/fusion-core","title":"Legacy Session"}"#
        let sessionFile = sessionDir.appendingPathComponent("ses-legacy-1.json")
        try Data(sessionJSON.utf8).write(to: sessionFile)
        try Self.setModificationDate(now, for: sessionFile)

        let msg1JSON = """
        {"id":"legacy-m1","sessionID":"ses-legacy-1","role":"assistant","modelID":"claude-opus-4-5","cost":0.25,"time":{"created":\(ts1)},"tokens":{"input":800,"output":200,"reasoning":50,"cache":{"read":150,"write":50}}}
        """
        let msg1File = messageDir.appendingPathComponent("legacy-m1.json")
        try Data(msg1JSON.utf8).write(to: msg1File)
        try Self.setModificationDate(now, for: msg1File)

        let userJSON = #"{"id":"legacy-u1","sessionID":"ses-legacy-1","role":"user","time":{"created":\#(ts1)}}"#
        let userFile = messageDir.appendingPathComponent("legacy-u1.json")
        try Data(userJSON.utf8).write(to: userFile)
        try Self.setModificationDate(now, for: userFile)

        let source = OpenCodeSource(
            rootDirectory: tempDir,
            fallbackDatabaseURL: nil,
            calendar: cal
        )

        let first = await source.load(since: todayStart, now: now)
        #expect(first.isInstalled == true)
        #expect(first.tokens.inputTokens == 800)
        #expect(first.tokens.outputTokens == 250)
        #expect(first.tokens.cacheCreationTokens == 50)
        #expect(first.tokens.cacheReadTokens == 150)
        #expect(first.tokens.totalTokens == 1250)
        #expect(first.sessionCount == 1)
        #expect(first.topProjects.first?.name == "fusion-core")
        #expect(first.topModels.first?.model == "claude-opus-4-5")
        #expect(abs((first.estimatedCostUSD ?? 0) - 0.25) < 0.0001)

        // Add a second legacy JSON file and verify cache picks it up cleanly
        let msg2JSON = """
        {"id":"legacy-m2","sessionID":"ses-legacy-1","role":"assistant","modelID":"claude-opus-4-5","cost":0.10,"time":{"created":\(ts2)},"tokens":{"input":300,"output":100,"reasoning":0,"cache":{"read":0,"write":0}}}
        """
        let msg2File = messageDir.appendingPathComponent("legacy-m2.json")
        try Data(msg2JSON.utf8).write(to: msg2File)
        try Self.setModificationDate(now.addingTimeInterval(2), for: msg2File)

        let second = await source.load(since: todayStart, now: now)
        #expect(second.tokens.totalTokens == 1650)
        #expect(abs((second.estimatedCostUSD ?? 0) - 0.35) < 0.0001)
    }

    @Test("Handles missing directories and emits soft formatWarning when all records are malformed")
    func missingDirectoryAndMalformedWarning() async throws {
        let tempDir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingRoot = tempDir.appendingPathComponent("missing-opencode", isDirectory: true)
        let missingFallback = tempDir.appendingPathComponent("missing-opencode.db")
        let missingSource = OpenCodeSource(
            rootDirectory: missingRoot,
            fallbackDatabaseURL: missingFallback,
            calendar: Self.utcCalendar()
        )
        #expect(missingSource.isInstalled() == false)
        let empty = await missingSource.load(since: Date().addingTimeInterval(-3600), now: Date())
        #expect(empty.isInstalled == false)
        #expect(empty.tokens == .zero)

        // Database with only malformed JSON rows triggers soft formatWarning
        let brokenDir = tempDir.appendingPathComponent("broken-opencode", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        let brokenDB = brokenDir.appendingPathComponent("opencode.db")
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        try Self.createOpenCodeDB(
            at: brokenDB,
            sessions: [],
            messages: [
                MessageRow(id: "bad-1", sessionId: "s1", timeCreated: nowMs, data: "not-json-1"),
                MessageRow(id: "bad-2", sessionId: "s1", timeCreated: nowMs, data: "not-json-2")
            ]
        )

        let brokenSource = OpenCodeSource(
            rootDirectory: brokenDir,
            fallbackDatabaseURL: nil,
            calendar: Self.utcCalendar()
        )
        let brokenUsage = await brokenSource.load(since: now.addingTimeInterval(-3600), now: now)
        #expect(brokenUsage.isInstalled == true)
        #expect(brokenUsage.tokens == .zero)
        #expect(brokenUsage.malformedLineCount == 2)
        #expect(brokenUsage.formatWarning != nil)
    }

    @Test("Safely handles huge floats, non-finite costs, WAL in chmod 555 dir with special path characters, and Today -> 30d -> Today isolation")
    func walReadOnlyHugeFloatNonFiniteCostAndRangeIsolation() async throws {
        let tempDir = try Self.makeTempDir()
        let specialDir = tempDir.appendingPathComponent("Application Support #1?%20", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: specialDir.path(percentEncoded: false))
            try? FileManager.default.removeItem(at: tempDir)
        }
        try FileManager.default.createDirectory(at: specialDir, withIntermediateDirectories: true)

        let cal = Self.utcCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))!
        let oldDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 0))!
        let nowMs = Int64(now.addingTimeInterval(-600).timeIntervalSince1970 * 1000)
        let oldMs = Int64(oldDate.timeIntervalSince1970 * 1000)

        let dbURL = specialDir.appendingPathComponent("opencode.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path(percentEncoded: false), &db) == SQLITE_OK)
        let conn = try #require(db)
        #expect(sqlite3_exec(conn, "PRAGMA journal_mode=WAL;", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(conn, "CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT, title TEXT);", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(conn, "CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT);", nil, nil, nil) == SQLITE_OK)

        let statements = [
            "INSERT INTO session VALUES ('s1', '/Users/dev/tokamak', 'Main');",
            // Valid row in WAL
            #"INSERT INTO message VALUES ('m-ok', 's1', \#(nowMs), '{"role":"assistant","modelID":"claude-sonnet-4-5","cost":0.12,"time":{"created":\#(nowMs)},"tokens":{"input":300,"output":100,"reasoning":0,"cache":{"read":50,"write":0}}}');"#,
            // Huge finite float 1e30 (must not trap!) + non-finite "Infinity" cost (must not bypass 0-token guard!)
            #"INSERT INTO message VALUES ('m-inf', 's1', \#(nowMs), '{"role":"assistant","modelID":"ghost-model","cost":"Infinity","time":{"created":\#(nowMs)},"tokens":{"input":1e30,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}}');"#,
            // Negative & NaN cost with real tokens -> cost ignored, tokens still counted
            #"INSERT INTO message VALUES ('m-nan', 's1', \#(nowMs), '{"role":"assistant","modelID":"claude-sonnet-4-5","cost":"NaN","time":{"created":\#(nowMs)},"tokens":{"input":100,"output":50,"reasoning":0,"cache":{"read":0,"write":0}}}');"#,
            // Old malformed row (20 days ago) — must NOT leak into Today malformedLineCount!
            #"INSERT INTO message VALUES ('m-old-bad', 's1', \#(oldMs), 'corrupt-old-json');"#
        ]
        for sql in statements {
            #expect(sqlite3_exec(conn, sql, nil, nil, nil) == SQLITE_OK)
        }

        let walPath = dbURL.path(percentEncoded: false) + "-wal"
        let walData = try Data(contentsOf: URL(fileURLWithPath: walPath))
        let dbSnapshot = try Data(contentsOf: dbURL)
        sqlite3_close_v2(conn)
        try dbSnapshot.write(to: dbURL)
        try walData.write(to: URL(fileURLWithPath: walPath))
        try? FileManager.default.removeItem(atPath: dbURL.path(percentEncoded: false) + "-shm")

        // Lock directory strictly read-only (chmod 555)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: specialDir.path(percentEncoded: false))

        let source = OpenCodeSource(rootDirectory: specialDir, fallbackDatabaseURL: nil, calendar: cal)

        let today = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        // m-ok (450) + m-nan (150) = 600; m-inf dropped cleanly without trapping or inflating models!
        #expect(today.tokens.totalTokens == 600)
        #expect(today.malformedLineCount == 0)
        #expect(today.formatWarning == nil)
        #expect(!today.topModels.map(\.model).contains("ghost-model"))
        #expect(abs((today.estimatedCostUSD ?? 0) - 0.12) < 0.0001)
        // Strictly read-only: NO -shm created in chmod 555 directory!
        #expect(!FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false) + "-shm"))

        // Expanding to 30d includes the 20-day-old malformed row
        let thirtyDays = await source.load(since: UsageRange.thirtyDays.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(thirtyDays.malformedLineCount == 1)

        // Shrinking back to Today isolates out-of-window malformed row
        let todayAfterShrink = await source.load(since: UsageRange.today.startDate(relativeTo: now, calendar: cal), now: now)
        #expect(todayAfterShrink.malformedLineCount == 0)
        #expect(todayAfterShrink.tokens.totalTokens == 600)
    }
}
