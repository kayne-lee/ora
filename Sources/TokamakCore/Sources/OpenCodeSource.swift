import Foundation
import SQLite3

public actor OpenCodeSource: UsageSource {
    public static var defaultFallbackDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/opencode/opencode.db", isDirectory: false)
    }

    public nonisolated let agent: AgentKind = .opencode
    public nonisolated let rootDirectory: URL
    public nonisolated let fallbackDatabaseURL: URL?

    private let calendar: Calendar
    private var sqliteCache: CachedSQLiteState?
    private var legacyMessageCache: [URL: CachedLegacyMessageFile] = [:]
    private var legacySessionCache: [URL: CachedLegacySessionFile] = [:]

    private struct SQLiteFileSignature: Equatable {
        let path: String
        let dbMtime: Date?
        let dbSize: UInt64
        let walMtime: Date?
        let walSize: UInt64
    }

    private struct CachedSQLiteState {
        let signature: SQLiteFileSignature
        let hasMessageTable: Bool
        let recordsByKey: [String: ParsedUsageRecord]
        /// Timestamps (nil if unparseable) of malformed rows so `load(since:now:)` can isolate them by active window.
        let malformedRowTimestamps: [Date?]
        /// Timestamps (nil if unparseable) of all inspected rows for active-window `formatWarning` evaluation.
        let inspectedRowTimestamps: [Date?]
    }

    private struct CachedLegacyMessageFile {
        let fileIdentifier: UInt64?
        let modificationDate: Date?
        let fileSize: UInt64
        let recordKey: String?
        let record: ParsedUsageRecord?
        let isMalformed: Bool
        let wasInspected: Bool
    }

    private struct CachedLegacySessionFile {
        let fileIdentifier: UInt64?
        let modificationDate: Date?
        let fileSize: UInt64
        let sessionId: String?
        let projectName: String?
    }

    private struct ParsedUsageRecord {
        let timestamp: Date
        let sessionId: String
        let projectName: String
        let model: String
        let tokens: TokenBreakdown
        let costUSD: Double?
    }

    // MARK: - Lightweight Legacy JSON Decodable Types (Privacy: never decodes message text/content)

    private struct LegacyMessageEnvelope: Decodable {
        let id: String?
        let sessionID: String?
        let role: String?
        let modelID: String?
        let providerID: String?
        let cost: Double?
        let time: LegacyTime?
        let tokens: LegacyTokens?
        let path: LegacyPath?
        let directory: String?

        enum CodingKeys: String, CodingKey {
            case id
            case sessionID
            case sessionIdSnake = "session_id"
            case role
            case modelID
            case modelIdSnake = "model_id"
            case providerID
            case providerIdSnake = "provider_id"
            case cost
            case time
            case tokens
            case path
            case directory
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id)
            sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
                ?? c.decodeIfPresent(String.self, forKey: .sessionIdSnake)
            role = try c.decodeIfPresent(String.self, forKey: .role)
            modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
                ?? c.decodeIfPresent(String.self, forKey: .modelIdSnake)
            providerID = try c.decodeIfPresent(String.self, forKey: .providerID)
                ?? c.decodeIfPresent(String.self, forKey: .providerIdSnake)
            cost = try c.decodeIfPresent(Double.self, forKey: .cost)
            time = try c.decodeIfPresent(LegacyTime.self, forKey: .time)
            tokens = try c.decodeIfPresent(LegacyTokens.self, forKey: .tokens)
            path = try c.decodeIfPresent(LegacyPath.self, forKey: .path)
            directory = try c.decodeIfPresent(String.self, forKey: .directory)
        }
    }

    private struct LegacyTime: Decodable {
        let created: Double?
    }

    private struct LegacyTokens: Decodable {
        let input: Int?
        let output: Int?
        let reasoning: Int?
        let cache: LegacyTokenCache?
    }

    private struct LegacyTokenCache: Decodable {
        let read: Int?
        let write: Int?
    }

    private struct LegacyPath: Decodable {
        let cwd: String?
        let root: String?
    }

    private struct LegacySessionEnvelope: Decodable {
        let id: String?
        let directory: String?
        let title: String?
    }

    // MARK: - Init

    public init(
        rootDirectory: URL = AgentKind.opencode.defaultLogDirectory,
        fallbackDatabaseURL: URL? = OpenCodeSource.defaultFallbackDatabaseURL,
        calendar: Calendar = .current
    ) {
        self.rootDirectory = rootDirectory
        self.fallbackDatabaseURL = fallbackDatabaseURL
        self.calendar = calendar
    }

    // MARK: - UsageSource

    public nonisolated func isInstalled() -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: rootDirectory.path(percentEncoded: false), isDirectory: &isDir), isDir.boolValue {
            return true
        }
        if let fallbackURL = fallbackDatabaseURL {
            var isFallbackDir: ObjCBool = false
            if fm.fileExists(atPath: fallbackURL.path(percentEncoded: false), isDirectory: &isFallbackDir),
               !isFallbackDir.boolValue {
                return true
            }
        }
        return false
    }

    public func load(since startDate: Date, now: Date = Date()) async -> AgentUsage {
        guard isInstalled() else {
            sqliteCache = nil
            legacyMessageCache.removeAll()
            legacySessionCache.removeAll()
            return .empty(agent: agent, isInstalled: false, now: now)
        }

        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: calendar)
        let scanCutoff = min(startDate, sevenDayStart)
        let upperBound = now.addingTimeInterval(60)

        var deduplicated: [String: ParsedUsageRecord] = [:]
        var totalMalformed = 0
        var totalInspected = 0
        var usedSQLitePrimary = false
        var hasValidRecordsInWindow = false

        // 1. Primary source: OpenCode v1.2+ SQLite database (strictly read-only)
        if let dbURL = resolveDatabaseURL() {
            let state = loadSQLiteState(at: dbURL)
            if state.hasMessageTable {
                usedSQLitePrimary = true
                deduplicated = state.recordsByKey
                totalMalformed = state.malformedRowTimestamps.reduce(into: 0) { count, ts in
                    if ts == nil || (ts! >= scanCutoff && ts! <= upperBound) {
                        count += 1
                    }
                }
                totalInspected = state.inspectedRowTimestamps.reduce(into: 0) { count, ts in
                    if ts == nil || (ts! >= scanCutoff && ts! <= upperBound) {
                        count += 1
                    }
                }
            }
        } else {
            sqliteCache = nil
        }

        // 2. Fallback source: legacy OpenCode pre-v1.2 flat JSON files under <root>/storage/message/**/*.json
        if !usedSQLitePrimary {
            let legacy = loadLegacyJSONMessages(scanCutoff: scanCutoff)
            deduplicated = legacy.recordsByKey
            totalMalformed = legacy.malformedCount
            totalInspected = legacy.inspectedCount
        }

        // 3. Aggregate totals
        var rangeTokens = TokenBreakdown.zero
        var rangeSessions: Set<String> = []
        var projectTokens: [String: TokenBreakdown] = [:]
        var projectSessions: [String: Set<String>] = [:]
        var modelTokens: [String: TokenBreakdown] = [:]
        var modelCounts: [String: Int] = [:]
        var dailyTokens: [Date: TokenBreakdown] = [:]
        var totalCostUSD = 0.0
        var hasReportedCost = false

        for record in deduplicated.values {
            guard record.timestamp <= upperBound else { continue }

            if record.timestamp >= scanCutoff {
                hasValidRecordsInWindow = true
                let dayKey = calendar.startOfDay(for: record.timestamp)
                dailyTokens[dayKey, default: .zero] += record.tokens
            }

            if record.timestamp >= startDate {
                rangeTokens += record.tokens
                rangeSessions.insert(record.sessionId)
                projectTokens[record.projectName, default: .zero] += record.tokens
                projectSessions[record.projectName, default: []].insert(record.sessionId)
                modelTokens[record.model, default: .zero] += record.tokens
                modelCounts[record.model, default: 0] += 1
                if let cost = record.costUSD, cost.isFinite {
                    totalCostUSD += max(0.0, cost)
                    hasReportedCost = true
                }
            }
        }

        let topProjects = projectTokens
            .map { name, tokens in
                ProjectUsage(
                    name: name,
                    tokens: tokens,
                    sessionCount: projectSessions[name]?.count ?? 0
                )
            }
            .sorted { lhs, rhs in
                if lhs.tokens.totalTokens != rhs.tokens.totalTokens {
                    return lhs.tokens.totalTokens > rhs.tokens.totalTokens
                }
                return lhs.name < rhs.name
            }

        let topModels = modelTokens
            .map { model, tokens in
                ModelUsage(
                    model: model,
                    tokens: tokens,
                    messageCount: modelCounts[model] ?? 0
                )
            }
            .sorted { lhs, rhs in
                if lhs.tokens.totalTokens != rhs.tokens.totalTokens {
                    return lhs.tokens.totalTokens > rhs.tokens.totalTokens
                }
                return lhs.model < rhs.model
            }

        let dailyTotals = dailyTokens
            .map { DailyUsage(date: $0.key, tokens: $0.value) }
            .sorted { $0.date < $1.date }

        let formatWarning: String?
        if totalMalformed > 0 && !hasValidRecordsInWindow && totalInspected > 0 {
            formatWarning = "Log format may have changed (\(totalMalformed) unreadable records)"
        } else {
            formatWarning = nil
        }

        return AgentUsage(
            agent: agent,
            isInstalled: true,
            tokens: rangeTokens,
            sessionCount: rangeSessions.count,
            rateLimits: [],
            topProjects: topProjects,
            topModels: topModels,
            dailyTotals: dailyTotals,
            malformedLineCount: totalMalformed,
            formatWarning: formatWarning,
            lastUpdated: now,
            estimatedCostUSD: hasReportedCost ? totalCostUSD : nil
        )
    }

    // MARK: - Primary Source: SQLite Read-Only

    private func resolveDatabaseURL() -> URL? {
        let fm = FileManager.default
        let primaryURL = rootDirectory.appendingPathComponent("opencode.db", isDirectory: false)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: primaryURL.path(percentEncoded: false), isDirectory: &isDir), !isDir.boolValue {
            return primaryURL
        }
        if let fallbackURL = fallbackDatabaseURL {
            var isFallbackDir: ObjCBool = false
            if fm.fileExists(atPath: fallbackURL.path(percentEncoded: false), isDirectory: &isFallbackDir),
               !isFallbackDir.boolValue {
                return fallbackURL
            }
        }
        return nil
    }

    private func loadSQLiteState(at dbURL: URL) -> CachedSQLiteState {
        let walURL = URL(fileURLWithPath: dbURL.path(percentEncoded: false) + "-wal")
        let signature = SQLiteFileSignature(
            path: dbURL.path(percentEncoded: false),
            dbMtime: Self.fileModDate(dbURL),
            dbSize: Self.fileSize(dbURL),
            walMtime: Self.fileModDate(walURL),
            walSize: Self.fileSize(walURL)
        )

        if let cached = sqliteCache, cached.signature == signature {
            return cached
        }

        let fresh = Self.readOpenCodeDatabase(at: dbURL, signature: signature)
        sqliteCache = fresh
        return fresh
    }

    private static func readOpenCodeDatabase(at dbURL: URL, signature: SQLiteFileSignature) -> CachedSQLiteState {
        let emptyState = CachedSQLiteState(
            signature: signature,
            hasMessageTable: false,
            recordsByKey: [:],
            malformedRowTimestamps: [],
            inspectedRowTimestamps: []
        )

        return ReadOnlySQLite.withConnection(to: dbURL) { db in
            let tables = existingTables(in: db, matching: ["message", "session_message", "session"])
            let messageTable: String?
            if tables.contains("message") {
                messageTable = "message"
            } else if tables.contains("session_message") {
                messageTable = "session_message"
            } else {
                messageTable = nil
            }

            guard let messageTable else {
                return emptyState
            }

            let messageColumns = tableColumns(in: db, table: messageTable)
            guard messageColumns.contains("data") else {
                return emptyState
            }

            var sessionProjects: [String: String] = [:]
            if tables.contains("session") {
                sessionProjects = loadSessionProjects(from: db)
            }

            let idExpr = messageColumns.contains("id") ? "id" : "NULL"
            let sessionIdExpr = messageColumns.contains("session_id") ? "session_id" : "NULL"
            let timeCreatedExpr = messageColumns.contains("time_created") ? "time_created" : "NULL"

            // Strictly extracts ONLY metadata & token fields — never reads message text/content (PRD §7 Privacy).
            // Guards all json_extract calls behind json_valid(data) = 1 so a malformed JSON row never aborts the query.
            let sql = """
            SELECT
                \(idExpr),
                \(sessionIdExpr),
                \(timeCreatedExpr),
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.role') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.modelID') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.providerID') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.cost') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.time.created') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.tokens.input') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.tokens.output') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.tokens.reasoning') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.tokens.cache.read') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.tokens.cache.write') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.id') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.sessionID') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.path.cwd') ELSE NULL END,
                CASE WHEN json_valid(data) = 1 THEN json_extract(data, '$.path.root') ELSE NULL END,
                json_valid(data)
            FROM "\(messageTable)"
            WHERE CASE
                WHEN json_valid(data) = 1 THEN json_extract(data, '$.role') = 'assistant'
                ELSE 1
            END
            """

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return CachedSQLiteState(
                    signature: signature,
                    hasMessageTable: true,
                    recordsByKey: [:],
                    malformedRowTimestamps: [],
                    inspectedRowTimestamps: []
                )
            }
            defer { sqlite3_finalize(stmt) }

            var recordsByKey: [String: ParsedUsageRecord] = [:]
            var malformedRowTimestamps: [Date?] = []
            var inspectedRowTimestamps: [Date?] = []
            var syntheticIndex = 0

            while sqlite3_step(stmt) == SQLITE_ROW {
                let colCreatedDate = columnDouble(stmt, index: 2).flatMap(dateFromEpoch)
                let isValidJSON = columnInt(stmt, index: 17) == 1
                guard isValidJSON else {
                    inspectedRowTimestamps.append(colCreatedDate)
                    malformedRowTimestamps.append(colCreatedDate)
                    continue
                }

                let role = columnString(stmt, index: 3)
                guard role == "assistant" else {
                    continue
                }

                let jsonCreatedDate = columnDouble(stmt, index: 7).flatMap(dateFromEpoch)
                let timestamp = jsonCreatedDate ?? colCreatedDate
                inspectedRowTimestamps.append(timestamp)

                guard let timestamp else {
                    malformedRowTimestamps.append(nil)
                    continue
                }

                let colId = columnString(stmt, index: 0)
                let jsonId = columnString(stmt, index: 13)
                let messageId = nonEmpty(colId) ?? nonEmpty(jsonId)

                let colSessionId = columnString(stmt, index: 1)
                let jsonSessionId = columnString(stmt, index: 14)
                let sessionId = nonEmpty(colSessionId) ?? nonEmpty(jsonSessionId) ?? "default"

                let input = max(0, columnInt(stmt, index: 8) ?? 0)
                let output = max(0, columnInt(stmt, index: 9) ?? 0)
                let reasoning = max(0, columnInt(stmt, index: 10) ?? 0)
                let cacheRead = max(0, columnInt(stmt, index: 11) ?? 0)
                let cacheWrite = max(0, columnInt(stmt, index: 12) ?? 0)

                let tokens = TokenBreakdown(
                    inputTokens: input,
                    outputTokens: output.saturatingAdd(reasoning),
                    cacheCreationTokens: cacheWrite,
                    cacheReadTokens: cacheRead
                )
                let rawCost = columnDouble(stmt, index: 6)
                let sanitizedCost = rawCost.flatMap { $0.isFinite ? max(0.0, $0) : nil }

                guard tokens.totalTokens > 0 || (sanitizedCost ?? 0) > 0 else {
                    continue
                }

                let modelId = nonEmpty(columnString(stmt, index: 4))
                let providerId = nonEmpty(columnString(stmt, index: 5))
                let model = modelId ?? providerId ?? "unknown"

                let pathCwd = columnString(stmt, index: 15)
                let pathRoot = columnString(stmt, index: 16)
                let projectName = sessionProjects[sessionId]
                    ?? projectName(fromPath: pathCwd)
                    ?? projectName(fromPath: pathRoot)
                    ?? "default"

                let dedupKey: String
                if let messageId {
                    dedupKey = "opencode:msg:\(messageId)"
                } else {
                    dedupKey = "opencode:row:\(syntheticIndex)"
                    syntheticIndex += 1
                }

                let record = ParsedUsageRecord(
                    timestamp: timestamp,
                    sessionId: sessionId,
                    projectName: projectName,
                    model: model,
                    tokens: tokens,
                    costUSD: sanitizedCost
                )
                mergeRecord(record, forKey: dedupKey, into: &recordsByKey)
            }

            return CachedSQLiteState(
                signature: signature,
                hasMessageTable: true,
                recordsByKey: recordsByKey,
                malformedRowTimestamps: malformedRowTimestamps,
                inspectedRowTimestamps: inspectedRowTimestamps
            )
        } ?? emptyState
    }

    private static func loadSessionProjects(from db: OpaquePointer) -> [String: String] {
        let cols = tableColumns(in: db, table: "session")
        guard cols.contains("id") else { return [:] }

        let dirExpr = cols.contains("directory") ? "directory" : "NULL"
        let titleExpr = cols.contains("title") ? "title" : "NULL"
        let sql = "SELECT id, \(dirExpr), \(titleExpr) FROM \"session\""

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return [:]
        }
        defer { sqlite3_finalize(stmt) }

        var projects: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let sessionId = nonEmpty(columnString(stmt, index: 0)) else { continue }
            let directory = columnString(stmt, index: 1)
            let title = columnString(stmt, index: 2)
            if let name = projectName(fromPath: directory) ?? nonEmpty(title) {
                projects[sessionId] = name
            }
        }
        return projects
    }

    // MARK: - Fallback Source: Legacy Flat JSON Files (<root>/storage/message/**/*.json)

    private struct LegacyLoadResult {
        let recordsByKey: [String: ParsedUsageRecord]
        let malformedCount: Int
        let inspectedCount: Int
    }

    private struct DiscoveredJSONFile {
        let url: URL
        let modificationDate: Date?
        let fileSize: UInt64
        let fileIdentifier: UInt64?
    }

    private func loadLegacyJSONMessages(scanCutoff: Date) -> LegacyLoadResult {
        let decoder = JSONDecoder()

        // 1. Optionally load legacy session metadata for project names (<root>/storage/session/**/*.json)
        let sessionsDir = rootDirectory.appendingPathComponent("storage/session", isDirectory: true)
        let sessionFiles = discoverJSONFiles(under: sessionsDir)
        let sessionFileSet = Set(sessionFiles.map(\.url))
        legacySessionCache = legacySessionCache.filter { sessionFileSet.contains($0.key) }

        var sessionProjects: [String: String] = [:]
        for file in sessionFiles {
            let cached = updateLegacySessionCache(for: file, decoder: decoder)
            if let sid = cached.sessionId, let project = cached.projectName {
                sessionProjects[sid] = project
            }
        }

        // 2. Load legacy message files (<root>/storage/message/**/*.json)
        let messagesDir = rootDirectory.appendingPathComponent("storage/message", isDirectory: true)
        let messageFiles = discoverJSONFiles(under: messagesDir)
        let messageFileSet = Set(messageFiles.map(\.url))
        legacyMessageCache = legacyMessageCache.filter { messageFileSet.contains($0.key) }

        var activeFiles: [DiscoveredJSONFile] = []
        for file in messageFiles {
            if let mtime = file.modificationDate, mtime < scanCutoff {
                continue
            }
            activeFiles.append(file)
        }
        activeFiles.sort { $0.url.path(percentEncoded: false) < $1.url.path(percentEncoded: false) }

        var recordsByKey: [String: ParsedUsageRecord] = [:]
        var malformedCount = 0
        var inspectedCount = 0

        for file in activeFiles {
            let cached = updateLegacyMessageCache(for: file, sessionProjects: sessionProjects, decoder: decoder)
            if cached.wasInspected {
                inspectedCount += 1
            }
            if cached.isMalformed {
                malformedCount += 1
            }
            if let key = cached.recordKey, let record = cached.record {
                // Re-resolve project name in case session metadata loaded after message file was cached.
                let resolvedProject: String
                if record.projectName == "default", let mapped = sessionProjects[record.sessionId] {
                    resolvedProject = mapped
                } else {
                    resolvedProject = record.projectName
                }
                let finalRecord = ParsedUsageRecord(
                    timestamp: record.timestamp,
                    sessionId: record.sessionId,
                    projectName: resolvedProject,
                    model: record.model,
                    tokens: record.tokens,
                    costUSD: record.costUSD
                )
                Self.mergeRecord(finalRecord, forKey: key, into: &recordsByKey)
            }
        }

        return LegacyLoadResult(
            recordsByKey: recordsByKey,
            malformedCount: malformedCount,
            inspectedCount: inspectedCount
        )
    }

    private func discoverJSONFiles(under directory: URL) -> [DiscoveredJSONFile] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isDir),
              isDir.boolValue else {
            return []
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [DiscoveredJSONFile] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "json" else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else {
                continue
            }
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path(percentEncoded: false))
            let fileId = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value
            results.append(
                DiscoveredJSONFile(
                    url: fileURL,
                    modificationDate: values.contentModificationDate,
                    fileSize: UInt64(max(0, values.fileSize ?? 0)),
                    fileIdentifier: fileId
                )
            )
        }
        return results
    }

    private func updateLegacySessionCache(
        for file: DiscoveredJSONFile,
        decoder: JSONDecoder
    ) -> CachedLegacySessionFile {
        if let cached = legacySessionCache[file.url],
           cached.fileIdentifier == file.fileIdentifier,
           cached.modificationDate == file.modificationDate,
           cached.fileSize == file.fileSize {
            return cached
        }

        var sessionId: String?
        var projectName: String?
        if let data = try? Data(contentsOf: file.url),
           let env = try? decoder.decode(LegacySessionEnvelope.self, from: data) {
            sessionId = Self.nonEmpty(env.id) ?? file.url.deletingPathExtension().lastPathComponent
            projectName = Self.projectName(fromPath: env.directory) ?? Self.nonEmpty(env.title)
        }

        let entry = CachedLegacySessionFile(
            fileIdentifier: file.fileIdentifier,
            modificationDate: file.modificationDate,
            fileSize: file.fileSize,
            sessionId: sessionId,
            projectName: projectName
        )
        legacySessionCache[file.url] = entry
        return entry
    }

    private func updateLegacyMessageCache(
        for file: DiscoveredJSONFile,
        sessionProjects: [String: String],
        decoder: JSONDecoder
    ) -> CachedLegacyMessageFile {
        if let cached = legacyMessageCache[file.url],
           cached.fileIdentifier == file.fileIdentifier,
           cached.modificationDate == file.modificationDate,
           cached.fileSize == file.fileSize {
            return cached
        }

        guard let data = try? Data(contentsOf: file.url) else {
            if !FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)) {
                legacyMessageCache.removeValue(forKey: file.url)
                return CachedLegacyMessageFile(
                    fileIdentifier: file.fileIdentifier,
                    modificationDate: file.modificationDate,
                    fileSize: file.fileSize,
                    recordKey: nil,
                    record: nil,
                    isMalformed: false,
                    wasInspected: false
                )
            }
            let entry = CachedLegacyMessageFile(
                fileIdentifier: file.fileIdentifier,
                modificationDate: file.modificationDate,
                fileSize: file.fileSize,
                recordKey: nil,
                record: nil,
                isMalformed: true,
                wasInspected: true
            )
            legacyMessageCache[file.url] = entry
            return entry
        }

        guard let env = try? decoder.decode(LegacyMessageEnvelope.self, from: data) else {
            let entry = CachedLegacyMessageFile(
                fileIdentifier: file.fileIdentifier,
                modificationDate: file.modificationDate,
                fileSize: file.fileSize,
                recordKey: nil,
                record: nil,
                isMalformed: true,
                wasInspected: true
            )
            legacyMessageCache[file.url] = entry
            return entry
        }

        guard env.role == "assistant" else {
            let entry = CachedLegacyMessageFile(
                fileIdentifier: file.fileIdentifier,
                modificationDate: file.modificationDate,
                fileSize: file.fileSize,
                recordKey: nil,
                record: nil,
                isMalformed: false,
                wasInspected: false
            )
            legacyMessageCache[file.url] = entry
            return entry
        }

        guard let created = env.time?.created,
              let timestamp = Self.dateFromEpoch(created) else {
            let entry = CachedLegacyMessageFile(
                fileIdentifier: file.fileIdentifier,
                modificationDate: file.modificationDate,
                fileSize: file.fileSize,
                recordKey: nil,
                record: nil,
                isMalformed: true,
                wasInspected: true
            )
            legacyMessageCache[file.url] = entry
            return entry
        }

        let input = max(0, env.tokens?.input ?? 0)
        let output = max(0, env.tokens?.output ?? 0)
        let reasoning = max(0, env.tokens?.reasoning ?? 0)
        let cacheRead = max(0, env.tokens?.cache?.read ?? 0)
        let cacheWrite = max(0, env.tokens?.cache?.write ?? 0)

        let tokens = TokenBreakdown(
            inputTokens: input,
            outputTokens: output.saturatingAdd(reasoning),
            cacheCreationTokens: cacheWrite,
            cacheReadTokens: cacheRead
        )
        let cost = env.cost.flatMap { $0.isFinite ? max(0.0, $0) : nil }

        guard tokens.totalTokens > 0 || (cost ?? 0) > 0 else {
            let entry = CachedLegacyMessageFile(
                fileIdentifier: file.fileIdentifier,
                modificationDate: file.modificationDate,
                fileSize: file.fileSize,
                recordKey: nil,
                record: nil,
                isMalformed: false,
                wasInspected: true
            )
            legacyMessageCache[file.url] = entry
            return entry
        }

        let parentFolderName = file.url.deletingLastPathComponent().lastPathComponent
        let sessionId = Self.nonEmpty(env.sessionID)
            ?? (parentFolderName == "message" ? "default" : parentFolderName)
        let messageId = Self.nonEmpty(env.id) ?? file.url.deletingPathExtension().lastPathComponent
        let model = Self.nonEmpty(env.modelID) ?? Self.nonEmpty(env.providerID) ?? "unknown"
        let projectName = sessionProjects[sessionId]
            ?? Self.projectName(fromPath: env.path?.cwd)
            ?? Self.projectName(fromPath: env.path?.root)
            ?? Self.projectName(fromPath: env.directory)
            ?? "default"

        let record = ParsedUsageRecord(
            timestamp: timestamp,
            sessionId: sessionId,
            projectName: projectName,
            model: model,
            tokens: tokens,
            costUSD: cost
        )

        let entry = CachedLegacyMessageFile(
            fileIdentifier: file.fileIdentifier,
            modificationDate: file.modificationDate,
            fileSize: file.fileSize,
            recordKey: "opencode:msg:\(messageId)",
            record: record,
            isMalformed: false,
            wasInspected: true
        )
        legacyMessageCache[file.url] = entry
        return entry
    }

    // MARK: - SQLite Helpers

    private static func existingTables(in db: OpaquePointer, matching names: [String]) -> Set<String> {
        let quoted = names.map { "'\($0)'" }.joined(separator: ", ")
        let sql = "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN (\(quoted))"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var found: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnString(stmt, index: 0) {
                found.insert(name)
            }
        }
        return found
    }

    private static func tableColumns(in db: OpaquePointer, table: String) -> Set<String> {
        let sql = "PRAGMA table_info(\"\(table)\")"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var columns: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnString(stmt, index: 1) {
                columns.insert(name)
            }
        }
        return columns
    }

    private static func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private static func columnInt(_ stmt: OpaquePointer, index: Int32) -> Int? {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_INTEGER:
            return Int(sqlite3_column_int64(stmt, index))
        case SQLITE_FLOAT:
            let val = sqlite3_column_double(stmt, index)
            guard val.isFinite else { return nil }
            let truncated = val.rounded(.towardZero)
            guard truncated >= Double(Int.min), truncated < Double(Int.max) else { return nil }
            return Int(exactly: truncated)
        case SQLITE_TEXT:
            return columnString(stmt, index: index).flatMap { Int($0) }
        default:
            return nil
        }
    }

    private static func columnDouble(_ stmt: OpaquePointer, index: Int32) -> Double? {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_FLOAT, SQLITE_INTEGER:
            let val = sqlite3_column_double(stmt, index)
            return val.isFinite ? val : nil
        case SQLITE_TEXT:
            return columnString(stmt, index: index).flatMap { raw -> Double? in
                guard let parsed = Double(raw), parsed.isFinite else { return nil }
                return parsed
            }
        default:
            return nil
        }
    }

    // MARK: - General Helpers

    private static func mergeRecord(
        _ candidate: ParsedUsageRecord,
        forKey key: String,
        into map: inout [String: ParsedUsageRecord]
    ) {
        if let existing = map[key] {
            if candidate.tokens.totalTokens > existing.tokens.totalTokens
                || (candidate.tokens.totalTokens == existing.tokens.totalTokens && candidate.timestamp > existing.timestamp) {
                map[key] = candidate
            }
        } else {
            map[key] = candidate
        }
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func projectName(fromPath path: String?) -> String? {
        guard let raw = nonEmpty(path) else { return nil }
        let last = URL(fileURLWithPath: raw).lastPathComponent
        return (last.isEmpty || last == "/") ? nil : last
    }

    private static func dateFromEpoch(_ value: Double) -> Date? {
        guard value.isFinite && value > 0 else { return nil }
        let seconds = value >= 10_000_000_000 ? (value / 1_000.0) : value
        return Date(timeIntervalSince1970: seconds)
    }

    private static func fileModDate(_ url: URL) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return attrs?[.modificationDate] as? Date
    }

    private static func fileSize(_ url: URL) -> UInt64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
    }
}
