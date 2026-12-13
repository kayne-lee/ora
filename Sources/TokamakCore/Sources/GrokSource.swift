import Foundation
import SQLite3

public actor GrokSource: UsageSource {
    public nonisolated let agent: AgentKind = .grok
    public nonisolated let rootDirectory: URL

    private let calendar: Calendar
    private var jsonlCache: [URL: CachedJSONLFileState] = [:]
    private var agentHostCache: [URL: CachedAgentHostSessionState] = [:]

    private struct CachedJSONLFileState {
        var offset: UInt64 = 0
        var fileIdentifier: UInt64?
        var modificationDate: Date?
        var fileSize: UInt64 = 0
        var recordsByKey: [String: ParsedUsageRecord] = [:]
        var nextSyntheticIndex: Int = 0
        var malformedLineCount: Int = 0
        var nonEmptyLineCount: Int = 0
    }

    private struct AgentHostFileSignature: Equatable {
        var metaMtime: Date?
        var metaSize: UInt64
        var modelMtime: Date?
        var modelSize: UInt64
        var sqliteMtime: Date?
        var sqliteSize: UInt64
        var walMtime: Date?
        var walSize: UInt64
    }

    private struct CachedAgentHostSessionState {
        var signature: AgentHostFileSignature
        var sessionMetadata: AgentHostSessionMetadata?
        var recordsByKey: [String: ParsedUsageRecord] = [:]
        var malformedCount: Int = 0
        var inspectedEntryCount: Int = 0
    }

    private struct AgentHostSessionMetadata {
        let sessionId: String
        let timestamp: Date
        let projectName: String
        let model: String
    }

    private struct ParsedUsageRecord {
        let timestamp: Date
        let sessionId: String
        let projectName: String
        let model: String
        let tokens: TokenBreakdown
    }

    // MARK: - Lightweight Decodable Types (Privacy: never decodes message/prompt text)

    private struct FlexibleTimestamp: Decodable {
        let date: Date

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let stringValue = try? container.decode(String.self) {
                let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = TimestampParser.parseISO8601(trimmed) {
                    self.date = parsed
                    return
                }
                if let numeric = Double(trimmed), let epochDate = GrokSource.dateFromEpoch(numeric) {
                    self.date = epochDate
                    return
                }
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid timestamp string")
            }
            if let intValue = try? container.decode(Int64.self),
               let epochDate = GrokSource.dateFromEpoch(Double(intValue)) {
                self.date = epochDate
                return
            }
            if let doubleValue = try? container.decode(Double.self),
               let epochDate = GrokSource.dateFromEpoch(doubleValue) {
                self.date = epochDate
                return
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported timestamp format")
        }
    }

    private struct PromptTokensDetails: Decodable {
        let cachedTokens: Int?

        enum CodingKeys: String, CodingKey {
            case cachedTokens = "cached_tokens"
            case cachedTokensCamel = "cachedTokens"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.cachedTokens = try c.decodeIfPresent(Int.self, forKey: .cachedTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .cachedTokensCamel)
        }
    }

    private struct CompletionTokensDetails: Decodable {
        let reasoningTokens: Int?

        enum CodingKeys: String, CodingKey {
            case reasoningTokens = "reasoning_tokens"
            case reasoningTokensCamel = "reasoningTokens"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.reasoningTokens = try c.decodeIfPresent(Int.self, forKey: .reasoningTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .reasoningTokensCamel)
        }
    }

    private struct RawUsage: Decodable {
        let promptTokens: Int?
        let inputTokens: Int?
        let completionTokens: Int?
        let outputTokens: Int?
        let cachedTokens: Int?
        let cachedInputTokens: Int?
        let cacheReadInputTokens: Int?
        let cacheCreationInputTokens: Int?
        let cacheWriteTokens: Int?
        let reasoningTokens: Int?
        let reasoningOutputTokens: Int?
        let totalTokens: Int?
        let promptTokensDetails: PromptTokensDetails?
        let completionTokensDetails: CompletionTokensDetails?

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case promptTokensCamel = "promptTokens"
            case inputTokens = "input_tokens"
            case inputTokensCamel = "inputTokens"
            case completionTokens = "completion_tokens"
            case completionTokensCamel = "completionTokens"
            case outputTokens = "output_tokens"
            case outputTokensCamel = "outputTokens"
            case cachedTokens = "cached_tokens"
            case cachedTokensCamel = "cachedTokens"
            case cachedInputTokens = "cached_input_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case cacheWriteTokens = "cache_write_tokens"
            case reasoningTokens = "reasoning_tokens"
            case reasoningTokensCamel = "reasoningTokens"
            case reasoningOutputTokens = "reasoning_output_tokens"
            case totalTokens = "total_tokens"
            case totalTokensCamel = "totalTokens"
            case promptTokensDetails = "prompt_tokens_details"
            case promptTokensDetailsCamel = "promptTokensDetails"
            case completionTokensDetails = "completion_tokens_details"
            case completionTokensDetailsCamel = "completionTokensDetails"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            promptTokens = try c.decodeIfPresent(Int.self, forKey: .promptTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .promptTokensCamel)
            inputTokens = try c.decodeIfPresent(Int.self, forKey: .inputTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .inputTokensCamel)
            completionTokens = try c.decodeIfPresent(Int.self, forKey: .completionTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .completionTokensCamel)
            outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .outputTokensCamel)
            cachedTokens = try c.decodeIfPresent(Int.self, forKey: .cachedTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .cachedTokensCamel)
            cachedInputTokens = try c.decodeIfPresent(Int.self, forKey: .cachedInputTokens)
            cacheReadInputTokens = try c.decodeIfPresent(Int.self, forKey: .cacheReadInputTokens)
            cacheCreationInputTokens = try c.decodeIfPresent(Int.self, forKey: .cacheCreationInputTokens)
            cacheWriteTokens = try c.decodeIfPresent(Int.self, forKey: .cacheWriteTokens)
            reasoningTokens = try c.decodeIfPresent(Int.self, forKey: .reasoningTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .reasoningTokensCamel)
            reasoningOutputTokens = try c.decodeIfPresent(Int.self, forKey: .reasoningOutputTokens)
            totalTokens = try c.decodeIfPresent(Int.self, forKey: .totalTokens)
                ?? c.decodeIfPresent(Int.self, forKey: .totalTokensCamel)
            promptTokensDetails = try c.decodeIfPresent(PromptTokensDetails.self, forKey: .promptTokensDetails)
                ?? c.decodeIfPresent(PromptTokensDetails.self, forKey: .promptTokensDetailsCamel)
            completionTokensDetails = try c.decodeIfPresent(CompletionTokensDetails.self, forKey: .completionTokensDetails)
                ?? c.decodeIfPresent(CompletionTokensDetails.self, forKey: .completionTokensDetailsCamel)
        }

        var hasAnyTokenField: Bool {
            promptTokens != nil || inputTokens != nil || completionTokens != nil || outputTokens != nil
                || cachedTokens != nil || cachedInputTokens != nil || cacheReadInputTokens != nil
                || cacheCreationInputTokens != nil || cacheWriteTokens != nil
                || reasoningTokens != nil || reasoningOutputTokens != nil
                || promptTokensDetails?.cachedTokens != nil
                || completionTokensDetails?.reasoningTokens != nil
        }
    }

    private struct RawNestedContainer: Decodable {
        let id: String?
        let model: String?
        let usage: RawUsage?
        let tokenUsage: RawUsage?

        enum CodingKeys: String, CodingKey {
            case id
            case model
            case usage
            case tokenUsage = "token_usage"
            case tokenUsageCamel = "tokenUsage"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            usage = try c.decodeIfPresent(RawUsage.self, forKey: .usage)
            tokenUsage = try c.decodeIfPresent(RawUsage.self, forKey: .tokenUsage)
                ?? c.decodeIfPresent(RawUsage.self, forKey: .tokenUsageCamel)
        }
    }

    // Decodes ONLY metadata and token usage fields — never message/prompt content (PRD §7 Privacy).
    private struct RawJSONLLine: Decodable {
        let timestamp: FlexibleTimestamp?
        let sessionId: String?
        let id: String?
        let requestId: String?
        let model: String?
        let cwd: String?
        let usage: RawUsage?
        let message: RawNestedContainer?
        let response: RawNestedContainer?

        enum CodingKeys: String, CodingKey {
            case timestamp
            case createdAt = "created_at"
            case createdAtCamel = "createdAt"
            case sessionId = "session_id"
            case sessionIdCamel = "sessionId"
            case id
            case requestId = "request_id"
            case requestIdCamel = "requestId"
            case model
            case modelId = "model_id"
            case modelIdCamel = "modelId"
            case cwd
            case workspace
            case usage
            case tokenUsage = "token_usage"
            case tokenUsageCamel = "tokenUsage"
            case message
            case response
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            timestamp = try c.decodeIfPresent(FlexibleTimestamp.self, forKey: .timestamp)
                ?? c.decodeIfPresent(FlexibleTimestamp.self, forKey: .createdAt)
                ?? c.decodeIfPresent(FlexibleTimestamp.self, forKey: .createdAtCamel)
            sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
                ?? c.decodeIfPresent(String.self, forKey: .sessionIdCamel)
            id = try c.decodeIfPresent(String.self, forKey: .id)
            requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
                ?? c.decodeIfPresent(String.self, forKey: .requestIdCamel)
            model = try c.decodeIfPresent(String.self, forKey: .model)
                ?? c.decodeIfPresent(String.self, forKey: .modelId)
                ?? c.decodeIfPresent(String.self, forKey: .modelIdCamel)
            cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
                ?? c.decodeIfPresent(String.self, forKey: .workspace)
            usage = try c.decodeIfPresent(RawUsage.self, forKey: .usage)
                ?? c.decodeIfPresent(RawUsage.self, forKey: .tokenUsage)
                ?? c.decodeIfPresent(RawUsage.self, forKey: .tokenUsageCamel)
            message = try c.decodeIfPresent(RawNestedContainer.self, forKey: .message)
            response = try c.decodeIfPresent(RawNestedContainer.self, forKey: .response)
        }
    }

    private struct RawAgentHostMeta: Decodable {
        let sessionId: String?
        let createdAtMs: FlexibleTimestamp?
        let updatedAtMs: FlexibleTimestamp?
        let workspacePaths: [String]?
        let workspacePath: String?
        let cwd: String?

        enum CodingKeys: String, CodingKey {
            case sessionId
            case sessionIdSnake = "session_id"
            case id
            case createdAtMs
            case createdAtMsSnake = "created_at_ms"
            case createdAt
            case createdAtSnake = "created_at"
            case updatedAtMs
            case updatedAtMsSnake = "updated_at_ms"
            case workspacePaths
            case workspacePathsSnake = "workspace_paths"
            case workspacePath
            case workspacePathSnake = "workspace_path"
            case cwd
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
                ?? c.decodeIfPresent(String.self, forKey: .sessionIdSnake)
                ?? c.decodeIfPresent(String.self, forKey: .id)
            createdAtMs = try c.decodeIfPresent(FlexibleTimestamp.self, forKey: .createdAtMs)
                ?? c.decodeIfPresent(FlexibleTimestamp.self, forKey: .createdAtMsSnake)
                ?? c.decodeIfPresent(FlexibleTimestamp.self, forKey: .createdAt)
                ?? c.decodeIfPresent(FlexibleTimestamp.self, forKey: .createdAtSnake)
            updatedAtMs = try c.decodeIfPresent(FlexibleTimestamp.self, forKey: .updatedAtMs)
                ?? c.decodeIfPresent(FlexibleTimestamp.self, forKey: .updatedAtMsSnake)
            workspacePaths = try c.decodeIfPresent([String].self, forKey: .workspacePaths)
                ?? c.decodeIfPresent([String].self, forKey: .workspacePathsSnake)
            workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
                ?? c.decodeIfPresent(String.self, forKey: .workspacePathSnake)
            cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        }
    }

    private struct RawModelFileJSON: Decodable {
        let model: String?
        let modelId: String?

        enum CodingKeys: String, CodingKey {
            case model
            case modelId
            case modelIdSnake = "model_id"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            modelId = try c.decodeIfPresent(String.self, forKey: .modelId)
                ?? c.decodeIfPresent(String.self, forKey: .modelIdSnake)
        }
    }

    // Selective recursive scanner for SQLite KV JSON blobs that NEVER decodes prompt/message text fields.
    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = nil
        }

        init?(intValue: Int) {
            self.stringValue = "\(intValue)"
            self.intValue = intValue
        }
    }

    private struct ExtractedSQLiteUsage {
        let id: String?
        let timestamp: Date?
        let model: String?
        let usage: RawUsage
    }

    private struct SQLiteUsageExtractor: Decodable {
        let entries: [ExtractedSQLiteUsage]

        private static let ignoredTextKeys: Set<String> = [
            "content", "text", "prompt", "body", "thinking", "reasoning",
            "system", "markdown", "html", "code", "diff", "stdout", "stderr",
            "arguments", "args", "input_text", "output_text", "message_text"
        ]

        private static let directUsageKeys: Set<String> = [
            "usage", "token_usage", "tokenUsage"
        ]

        private static let nestedContainerKeys: Set<String> = [
            "response", "result", "metadata", "metrics", "stats", "data",
            "events", "items", "turns", "steps", "messages", "entries",
            "records", "history", "payload", "generations", "runs"
        ]

        init(from decoder: Decoder) throws {
            var collected: [ExtractedSQLiteUsage] = []
            try Self.extract(from: decoder, inheritedModel: nil, inheritedTimestamp: nil, inheritedId: nil, into: &collected, depth: 0)
            self.entries = collected
        }

        private static func extract(
            from decoder: Decoder,
            inheritedModel: String?,
            inheritedTimestamp: Date?,
            inheritedId: String?,
            into collected: inout [ExtractedSQLiteUsage],
            depth: Int
        ) throws {
            guard depth < 8 else { return }

            if let container = try? decoder.container(keyedBy: DynamicCodingKey.self) {
                let model = decodeString(container, keys: ["model", "model_id", "modelId", "modelID"]) ?? inheritedModel
                let timestamp = decodeTimestamp(container, keys: ["timestamp", "created_at", "createdAt", "createdAtMs", "updatedAtMs"]) ?? inheritedTimestamp
                let recordId = decodeString(container, keys: ["id", "request_id", "requestId", "response_id", "responseId"]) ?? inheritedId

                var foundDirectUsage = false
                for keyName in directUsageKeys {
                    if let key = DynamicCodingKey(stringValue: keyName),
                       container.contains(key),
                       let usage = try? container.decode(RawUsage.self, forKey: key),
                       usage.hasAnyTokenField {
                        collected.append(ExtractedSQLiteUsage(id: recordId, timestamp: timestamp, model: model, usage: usage))
                        foundDirectUsage = true
                    }
                }

                // Check if this object itself is a usage dictionary (e.g. {"prompt_tokens": 100, "completion_tokens": 50}).
                if !foundDirectUsage,
                   let directUsage = try? RawUsage(from: decoder),
                   directUsage.hasAnyTokenField {
                    collected.append(ExtractedSQLiteUsage(id: recordId, timestamp: timestamp, model: model, usage: directUsage))
                    return
                }

                for key in container.allKeys {
                    let name = key.stringValue
                    if ignoredTextKeys.contains(name) || directUsageKeys.contains(name) {
                        continue
                    }
                    guard nestedContainerKeys.contains(name) else {
                        continue
                    }
                    if let nestedDecoder = try? container.superDecoder(forKey: key) {
                        try? extract(
                            from: nestedDecoder,
                            inheritedModel: model,
                            inheritedTimestamp: timestamp,
                            inheritedId: recordId,
                            into: &collected,
                            depth: depth + 1
                        )
                    }
                }
            } else if var unkeyed = try? decoder.unkeyedContainer() {
                while !unkeyed.isAtEnd {
                    if let elemDecoder = try? unkeyed.superDecoder() {
                        try? extract(
                            from: elemDecoder,
                            inheritedModel: inheritedModel,
                            inheritedTimestamp: inheritedTimestamp,
                            inheritedId: inheritedId,
                            into: &collected,
                            depth: depth + 1
                        )
                    } else {
                        break
                    }
                }
            }
        }

        private static func decodeString(
            _ container: KeyedDecodingContainer<DynamicCodingKey>,
            keys: [String]
        ) -> String? {
            for keyName in keys {
                if let key = DynamicCodingKey(stringValue: keyName),
                   let value = try? container.decodeIfPresent(String.self, forKey: key),
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return nil
        }

        private static func decodeTimestamp(
            _ container: KeyedDecodingContainer<DynamicCodingKey>,
            keys: [String]
        ) -> Date? {
            for keyName in keys {
                if let key = DynamicCodingKey(stringValue: keyName),
                   let ts = try? container.decodeIfPresent(FlexibleTimestamp.self, forKey: key) {
                    return ts.date
                }
            }
            return nil
        }
    }

    // MARK: - Init

    public init(
        rootDirectory: URL = AgentKind.grok.defaultLogDirectory,
        calendar: Calendar = .current
    ) {
        self.rootDirectory = rootDirectory
        self.calendar = calendar
    }

    // MARK: - UsageSource

    public func load(since startDate: Date, now: Date = Date()) async -> AgentUsage {
        guard isInstalled() else {
            jsonlCache.removeAll()
            agentHostCache.removeAll()
            return .empty(agent: agent, isInstalled: false, now: now)
        }

        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: calendar)
        let scanCutoff = min(startDate, sevenDayStart)
        let upperBound = now.addingTimeInterval(60)
        let decoder = JSONDecoder()

        // 1. Scan JSONL transcripts under <root>/sessions/**/*.jsonl
        let sessionsRoot = rootDirectory.appendingPathComponent("sessions", isDirectory: true)
        let discoveredJSONLs = discoverJSONLFiles(under: sessionsRoot)
        let discoveredJSONLSet = Set(discoveredJSONLs.map(\.url))
        jsonlCache = jsonlCache.filter { discoveredJSONLSet.contains($0.key) }

        var activeJSONLURLs: [URL] = []
        for file in discoveredJSONLs {
            if let mtime = file.modificationDate, mtime < scanCutoff {
                continue
            }
            updateJSONLCache(for: file, sessionsRoot: sessionsRoot, decoder: decoder)
            activeJSONLURLs.append(file.url)
        }
        activeJSONLURLs.sort { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }

        // 2. Scan Grok agent-host sessions under <root>/agent-host/sessions/<uuid>/
        let agentHostRoot = rootDirectory.appendingPathComponent("agent-host/sessions", isDirectory: true)
        let discoveredSessionDirs = discoverAgentHostSessionDirs(under: agentHostRoot)
        let discoveredSessionDirSet = Set(discoveredSessionDirs.map(\.url))
        agentHostCache = agentHostCache.filter { discoveredSessionDirSet.contains($0.key) }

        var activeAgentHostURLs: [URL] = []
        for sessionDir in discoveredSessionDirs {
            if let latestMtime = sessionDir.latestModificationDate, latestMtime < scanCutoff {
                continue
            }
            updateAgentHostCache(for: sessionDir.url, decoder: decoder)
            activeAgentHostURLs.append(sessionDir.url)
        }
        activeAgentHostURLs.sort { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }

        // 3. Merge and deduplicate records across both layouts
        var deduplicated: [String: ParsedUsageRecord] = [:]
        var totalMalformed = 0
        var totalInspected = 0

        for url in activeJSONLURLs {
            guard let state = jsonlCache[url] else { continue }
            totalMalformed += state.malformedLineCount
            totalInspected += state.nonEmptyLineCount
            for (key, record) in state.recordsByKey {
                mergeRecord(record, forKey: key, into: &deduplicated)
            }
        }

        var agentHostMetadataSessions: [AgentHostSessionMetadata] = []
        for url in activeAgentHostURLs {
            guard let state = agentHostCache[url] else { continue }
            totalMalformed += state.malformedCount
            totalInspected += state.inspectedEntryCount
            if let meta = state.sessionMetadata {
                agentHostMetadataSessions.append(meta)
            }
            for (key, record) in state.recordsByKey {
                mergeRecord(record, forKey: key, into: &deduplicated)
            }
        }

        // 4. Aggregate totals for selected range and 7-day sparkline
        var rangeTokens = TokenBreakdown.zero
        var rangeSessions: Set<String> = []
        var projectTokens: [String: TokenBreakdown] = [:]
        var projectSessions: [String: Set<String>] = [:]
        var modelTokens: [String: TokenBreakdown] = [:]
        var modelCounts: [String: Int] = [:]
        var dailyTokens: [Date: TokenBreakdown] = [:]

        for record in deduplicated.values {
            guard record.timestamp <= upperBound else { continue }

            if record.timestamp >= scanCutoff {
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
            }
        }

        // Count agent-host sessions with metadata in the selected range even if they have no token blobs yet.
        for meta in agentHostMetadataSessions {
            guard meta.timestamp >= startDate && meta.timestamp <= upperBound else { continue }
            rangeSessions.insert(meta.sessionId)
            projectSessions[meta.projectName, default: []].insert(meta.sessionId)
            if projectTokens[meta.projectName] == nil {
                projectTokens[meta.projectName] = .zero
            }
            if modelTokens[meta.model] == nil {
                modelTokens[meta.model] = .zero
            }
            if modelCounts[meta.model] == nil {
                modelCounts[meta.model] = 0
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
                if lhs.sessionCount != rhs.sessionCount {
                    return lhs.sessionCount > rhs.sessionCount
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
        if totalMalformed > 0 && deduplicated.isEmpty && agentHostMetadataSessions.isEmpty && totalInspected > 0 {
            formatWarning = "Log format may have changed (\(totalMalformed) unreadable lines)"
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
            lastUpdated: now
        )
    }

    // MARK: - JSONL Discovery & Incremental Parsing

    private struct DiscoveredFile {
        let url: URL
        let modificationDate: Date?
        let fileSize: UInt64
        let fileIdentifier: UInt64?
    }

    private func discoverJSONLFiles(under directory: URL) -> [DiscoveredFile] {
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

        var results: [DiscoveredFile] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else {
                continue
            }
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path(percentEncoded: false))
            let fileId = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value
            results.append(
                DiscoveredFile(
                    url: fileURL,
                    modificationDate: values.contentModificationDate,
                    fileSize: UInt64(max(0, values.fileSize ?? 0)),
                    fileIdentifier: fileId
                )
            )
        }
        return results
    }

    private func updateJSONLCache(for file: DiscoveredFile, sessionsRoot: URL, decoder: JSONDecoder) {
        var state = jsonlCache[file.url] ?? CachedJSONLFileState()

        let sameIdentifier = state.fileIdentifier != nil && state.fileIdentifier == file.fileIdentifier
        let sameMtime = state.modificationDate != nil && state.modificationDate == file.modificationDate

        if sameIdentifier && sameMtime && state.fileSize == file.fileSize && state.offset == file.fileSize {
            return
        }

        let inPlaceSameSizeOverwrite = sameIdentifier && !sameMtime && file.fileSize == state.offset && state.offset > 0

        let fallbackProject = Self.projectName(fromFolderOf: file.url, sessionsRoot: sessionsRoot)
        let fallbackSession = file.url.deletingPathExtension().lastPathComponent
        let filePath = file.url.path(percentEncoded: false)

        guard let summary = try? IncrementalLineReader.forEachNewLine(
            from: file.url,
            startingAt: state.offset,
            previousFileIdentifier: state.fileIdentifier,
            forceReset: inPlaceSameSizeOverwrite,
            onReset: {
                state.recordsByKey.removeAll()
                state.nextSyntheticIndex = 0
                state.malformedLineCount = 0
                state.nonEmptyLineCount = 0
            },
            handler: { lineData in
                guard Self.hasNonWhitespaceBytes(lineData) else { return }
                state.nonEmptyLineCount += 1

                guard let raw = try? decoder.decode(RawJSONLLine.self, from: lineData) else {
                    state.malformedLineCount += 1
                    return
                }

                guard let rawUsage = raw.usage
                    ?? raw.message?.usage
                    ?? raw.message?.tokenUsage
                    ?? raw.response?.usage
                    ?? raw.response?.tokenUsage else {
                    return
                }

                let tokens = Self.breakdown(from: rawUsage)
                guard tokens.totalTokens > 0 else { return }

                guard let timestamp = raw.timestamp?.date else {
                    state.malformedLineCount += 1
                    return
                }

                let dedupKey: String
                if let primaryId = raw.id, !primaryId.isEmpty {
                    dedupKey = "grok:id:\(primaryId)"
                } else if let requestId = raw.requestId, !requestId.isEmpty {
                    dedupKey = "grok:req:\(requestId)"
                } else if let nestedId = raw.message?.id ?? raw.response?.id, !nestedId.isEmpty {
                    dedupKey = "grok:msg:\(nestedId)"
                } else {
                    dedupKey = "grok:line:\(filePath):\(state.nextSyntheticIndex)"
                    state.nextSyntheticIndex += 1
                }

                let projectName = Self.projectName(fromPath: raw.cwd) ?? fallbackProject
                let model = Self.normalizedModelName(raw.model ?? raw.message?.model ?? raw.response?.model)
                let sessionId = (raw.sessionId?.isEmpty == false ? raw.sessionId! : fallbackSession)

                let record = ParsedUsageRecord(
                    timestamp: timestamp,
                    sessionId: sessionId,
                    projectName: projectName,
                    model: model,
                    tokens: tokens
                )

                Self.mergeRecordStatic(record, forKey: dedupKey, into: &state.recordsByKey)
            }
        ) else {
            return
        }

        state.offset = summary.newOffset
        state.fileIdentifier = summary.fileIdentifier
        state.modificationDate = file.modificationDate
        state.fileSize = summary.fileSize
        jsonlCache[file.url] = state
    }

    // MARK: - Agent-Host Discovery & Read-Only SQLite Parsing

    private struct DiscoveredSessionDir {
        let url: URL
        let latestModificationDate: Date?
    }

    private func discoverAgentHostSessionDirs(under directory: URL) -> [DiscoveredSessionDir] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isDir),
              isDir.boolValue else {
            return []
        }

        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [DiscoveredSessionDir] = []
        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                  values.isDirectory == true else {
                continue
            }

            let candidateFiles = [
                entry.appendingPathComponent("meta.json"),
                entry.appendingPathComponent("grok-session-model"),
                entry.appendingPathComponent("session.sqlite"),
                entry.appendingPathComponent("session.sqlite-wal")
            ]

            var latestMtime = values.contentModificationDate
            for candidate in candidateFiles {
                if let attrs = try? fm.attributesOfItem(atPath: candidate.path(percentEncoded: false)),
                   let mtime = attrs[.modificationDate] as? Date {
                    if let current = latestMtime {
                        if mtime > current { latestMtime = mtime }
                    } else {
                        latestMtime = mtime
                    }
                }
            }

            results.append(DiscoveredSessionDir(url: entry, latestModificationDate: latestMtime))
        }
        return results
    }

    private func updateAgentHostCache(for sessionDir: URL, decoder: JSONDecoder) {
        let metaURL = sessionDir.appendingPathComponent("meta.json")
        let modelURL = sessionDir.appendingPathComponent("grok-session-model")
        let sqliteURL = sessionDir.appendingPathComponent("session.sqlite")
        let walURL = sessionDir.appendingPathComponent("session.sqlite-wal")

        let signature = AgentHostFileSignature(
            metaMtime: Self.fileModDate(metaURL),
            metaSize: Self.fileSize(metaURL),
            modelMtime: Self.fileModDate(modelURL),
            modelSize: Self.fileSize(modelURL),
            sqliteMtime: Self.fileModDate(sqliteURL),
            sqliteSize: Self.fileSize(sqliteURL),
            walMtime: Self.fileModDate(walURL),
            walSize: Self.fileSize(walURL)
        )

        if let cached = agentHostCache[sessionDir], cached.signature == signature {
            return
        }

        let fm = FileManager.default
        let fallbackSessionId = sessionDir.lastPathComponent
        var malformedCount = 0
        var inspectedCount = 0

        // 1. Read grok-session-model
        var defaultModel = "unknown"
        if fm.fileExists(atPath: modelURL.path(percentEncoded: false)),
           let modelData = try? Data(contentsOf: modelURL) {
            defaultModel = Self.parseModelFile(modelData, decoder: decoder)
        }

        // 2. Read meta.json
        var sessionMetadata: AgentHostSessionMetadata?
        if fm.fileExists(atPath: metaURL.path(percentEncoded: false)) {
            inspectedCount += 1
            if let metaData = try? Data(contentsOf: metaURL),
               let rawMeta = try? decoder.decode(RawAgentHostMeta.self, from: metaData) {
                let sessionId = (rawMeta.sessionId?.isEmpty == false ? rawMeta.sessionId! : fallbackSessionId)
                let timestamp = rawMeta.updatedAtMs?.date
                    ?? rawMeta.createdAtMs?.date
                    ?? signature.metaMtime
                    ?? signature.sqliteMtime
                let workspacePath = rawMeta.workspacePaths?.first(where: { !$0.isEmpty })
                    ?? rawMeta.workspacePath
                    ?? rawMeta.cwd
                let projectName = Self.projectName(fromPath: workspacePath) ?? "default"

                if let timestamp {
                    sessionMetadata = AgentHostSessionMetadata(
                        sessionId: sessionId,
                        timestamp: timestamp,
                        projectName: projectName,
                        model: defaultModel
                    )
                }
            } else {
                malformedCount += 1
            }
        }

        // 3. Scan session.sqlite strictly read-only for usage JSON blobs
        var recordsByKey: [String: ParsedUsageRecord] = [:]
        if fm.fileExists(atPath: sqliteURL.path(percentEncoded: false)) {
            let fallbackTimestamp = sessionMetadata?.timestamp ?? signature.sqliteMtime ?? signature.metaMtime
            let sessionId = sessionMetadata?.sessionId ?? fallbackSessionId
            let projectName = sessionMetadata?.projectName ?? "default"

            let sqliteResult = Self.readAgentHostSQLite(
                at: sqliteURL,
                sessionId: sessionId,
                projectName: projectName,
                defaultModel: defaultModel,
                fallbackTimestamp: fallbackTimestamp,
                decoder: decoder
            )
            recordsByKey = sqliteResult.recordsByKey
            malformedCount += sqliteResult.malformedCount
            inspectedCount += sqliteResult.inspectedCount
        }

        agentHostCache[sessionDir] = CachedAgentHostSessionState(
            signature: signature,
            sessionMetadata: sessionMetadata,
            recordsByKey: recordsByKey,
            malformedCount: malformedCount,
            inspectedEntryCount: inspectedCount
        )
    }

    private struct SQLiteScanResult {
        var recordsByKey: [String: ParsedUsageRecord] = [:]
        var malformedCount: Int = 0
        var inspectedCount: Int = 0
    }

    private static func readAgentHostSQLite(
        at sqliteURL: URL,
        sessionId: String,
        projectName: String,
        defaultModel: String,
        fallbackTimestamp: Date?,
        decoder: JSONDecoder
    ) -> SQLiteScanResult {
        var result = SQLiteScanResult()

        guard let db = openReadOnlySQLite(at: sqliteURL) else {
            return result
        }
        defer { sqlite3_close(db) }

        let targetTables = existingKVTables(in: db)
        let sqlitePath = sqliteURL.path(percentEncoded: false)
        var syntheticIndex = 0

        for tableName in targetTables {
            let query = "SELECT key, value FROM \"\(tableName)\""
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                continue
            }
            defer { sqlite3_finalize(stmt) }

            while sqlite3_step(stmt) == SQLITE_ROW {
                let rowKey: String
                if let keyPtr = sqlite3_column_text(stmt, 0) {
                    rowKey = String(cString: keyPtr)
                } else {
                    rowKey = "\(syntheticIndex)"
                }

                guard let rawBlob = readColumnData(stmt, index: 1), !rawBlob.isEmpty else {
                    continue
                }

                // Fast byte pre-filter so unrelated KV blobs are never decoded.
                guard blobMayContainUsage(rawBlob) else {
                    continue
                }

                result.inspectedCount += 1

                guard let extracted = try? decoder.decode(SQLiteUsageExtractor.self, from: rawBlob) else {
                    result.malformedCount += 1
                    continue
                }

                for (entryOffset, entry) in extracted.entries.enumerated() {
                    let tokens = breakdown(from: entry.usage)
                    guard tokens.totalTokens > 0 else { continue }
                    guard let timestamp = entry.timestamp ?? fallbackTimestamp else { continue }

                    let dedupKey: String
                    if let entryId = entry.id, !entryId.isEmpty {
                        dedupKey = "grok:sqlite:id:\(sessionId):\(entryId)"
                    } else {
                        dedupKey = "grok:sqlite:\(sqlitePath):\(tableName):\(rowKey):\(entryOffset)"
                        syntheticIndex += 1
                    }

                    let model = normalizedModelName(entry.model ?? defaultModel)
                    let record = ParsedUsageRecord(
                        timestamp: timestamp,
                        sessionId: sessionId,
                        projectName: projectName,
                        model: model,
                        tokens: tokens
                    )
                    mergeRecordStatic(record, forKey: dedupKey, into: &result.recordsByKey)
                }
            }
        }

        return result
    }

    private static func openReadOnlySQLite(at url: URL) -> OpaquePointer? {
        let path = url.path(percentEncoded: false)
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return nil }

        let walExists = fm.fileExists(atPath: path + "-wal")
        let encodedPath = escapeSQLiteURIPath(path)

        let attempts: [(String, Int32)]
        if walExists {
            attempts = [
                ("file:\(encodedPath)?mode=ro", SQLITE_OPEN_READONLY | SQLITE_OPEN_URI),
                ("file:\(encodedPath)?mode=ro&immutable=1", SQLITE_OPEN_READONLY | SQLITE_OPEN_URI),
                (path, SQLITE_OPEN_READONLY)
            ]
        } else {
            attempts = [
                ("file:\(encodedPath)?mode=ro&immutable=1", SQLITE_OPEN_READONLY | SQLITE_OPEN_URI),
                ("file:\(encodedPath)?mode=ro", SQLITE_OPEN_READONLY | SQLITE_OPEN_URI),
                (path, SQLITE_OPEN_READONLY)
            ]
        }

        for (target, flags) in attempts {
            var db: OpaquePointer?
            if sqlite3_open_v2(target, &db, flags, nil) == SQLITE_OK, let db {
                sqlite3_busy_timeout(db, 100)
                return db
            }
            if let db {
                sqlite3_close(db)
            }
        }
        return nil
    }

    private static func escapeSQLiteURIPath(_ path: String) -> String {
        path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "?", with: "%3F")
            .replacingOccurrences(of: "#", with: "%23")
    }

    private static func existingKVTables(in db: OpaquePointer) -> [String] {
        let sql = "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('cursorDiskKV', 'ItemTable')"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var tables: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 0) {
                tables.append(String(cString: ptr))
            }
        }
        return tables
    }

    private static func readColumnData(_ stmt: OpaquePointer, index: Int32) -> Data? {
        let colType = sqlite3_column_type(stmt, index)
        switch colType {
        case SQLITE_TEXT:
            guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
            let count = Int(sqlite3_column_bytes(stmt, index))
            return Data(bytes: ptr, count: count)
        case SQLITE_BLOB:
            guard let ptr = sqlite3_column_blob(stmt, index) else { return nil }
            let count = Int(sqlite3_column_bytes(stmt, index))
            return Data(bytes: ptr, count: count)
        default:
            return nil
        }
    }

    private static let usageNeedleTokens: [Data] = [
        Data("prompt_tokens".utf8),
        Data("input_tokens".utf8),
        Data("promptTokens".utf8),
        Data("inputTokens".utf8),
        Data("token_usage".utf8),
        Data("tokenUsage".utf8),
        Data("\"usage\"".utf8)
    ]

    private static func blobMayContainUsage(_ data: Data) -> Bool {
        for needle in usageNeedleTokens {
            if data.range(of: needle) != nil {
                return true
            }
        }
        return false
    }

    // MARK: - Helpers

    private static func breakdown(from usage: RawUsage) -> TokenBreakdown {
        let rawCached = max(
            0,
            usage.cachedTokens
                ?? usage.promptTokensDetails?.cachedTokens
                ?? usage.cachedInputTokens
                ?? usage.cacheReadInputTokens
                ?? 0
        )
        let cacheCreation = max(0, usage.cacheCreationInputTokens ?? usage.cacheWriteTokens ?? 0)

        let nonCachedInput: Int
        let cacheRead: Int

        if let prompt = usage.promptTokens {
            // OpenAI/xAI `prompt_tokens` already includes cached tokens.
            let p = max(0, prompt)
            nonCachedInput = max(0, p - rawCached)
            cacheRead = rawCached
        } else if let input = usage.inputTokens {
            let inp = max(0, input)
            let isOpenAIStyleCached = usage.cachedTokens != nil
                || usage.promptTokensDetails?.cachedTokens != nil
                || usage.cachedInputTokens != nil
            if isOpenAIStyleCached {
                nonCachedInput = max(0, inp - rawCached)
            } else {
                nonCachedInput = inp
            }
            cacheRead = rawCached
        } else {
            nonCachedInput = 0
            cacheRead = rawCached
        }

        let rawOutput = max(0, usage.completionTokens ?? usage.outputTokens ?? 0)
        let topReasoning = usage.reasoningTokens ?? usage.reasoningOutputTokens
        let nestedReasoning = usage.completionTokensDetails?.reasoningTokens
        let reasoning = max(0, topReasoning ?? nestedReasoning ?? 0)

        let outputTokens: Int
        if let total = usage.totalTokens, total > 0, reasoning > 0 {
            let rawInputTotal = max(0, usage.promptTokens ?? usage.inputTokens ?? 0)
            if total >= rawInputTotal + rawOutput + reasoning {
                outputTokens = rawOutput + reasoning
            } else {
                outputTokens = max(rawOutput, reasoning)
            }
        } else if topReasoning != nil && nestedReasoning == nil {
            outputTokens = rawOutput + reasoning
        } else {
            outputTokens = max(rawOutput, reasoning)
        }

        return TokenBreakdown(
            inputTokens: nonCachedInput,
            outputTokens: outputTokens,
            cacheCreationTokens: cacheCreation,
            cacheReadTokens: cacheRead
        )
    }

    private func mergeRecord(
        _ candidate: ParsedUsageRecord,
        forKey key: String,
        into map: inout [String: ParsedUsageRecord]
    ) {
        Self.mergeRecordStatic(candidate, forKey: key, into: &map)
    }

    private static func mergeRecordStatic(
        _ candidate: ParsedUsageRecord,
        forKey key: String,
        into map: inout [String: ParsedUsageRecord]
    ) {
        if let existing = map[key] {
            if shouldReplace(existing: existing, with: candidate) {
                map[key] = candidate
            }
        } else {
            map[key] = candidate
        }
    }

    private static func shouldReplace(existing: ParsedUsageRecord, with candidate: ParsedUsageRecord) -> Bool {
        if candidate.tokens.outputTokens != existing.tokens.outputTokens {
            return candidate.tokens.outputTokens > existing.tokens.outputTokens
        }
        if candidate.tokens.totalTokens != existing.tokens.totalTokens {
            return candidate.tokens.totalTokens > existing.tokens.totalTokens
        }
        return candidate.timestamp > existing.timestamp
    }

    private static func parseModelFile(_ data: Data, decoder: JSONDecoder) -> String {
        let rawText = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else { return "unknown" }
        if rawText.hasPrefix("{"),
           let parsed = try? decoder.decode(RawModelFileJSON.self, from: data),
           let modelName = parsed.model ?? parsed.modelId {
            return normalizedModelName(modelName)
        }
        return normalizedModelName(rawText)
    }

    private static func projectName(fromFolderOf fileURL: URL, sessionsRoot: URL) -> String {
        let rootPath = sessionsRoot.standardizedFileURL.path(percentEncoded: false)
        let parentURL = fileURL.deletingLastPathComponent().standardizedFileURL
        let parentPath = parentURL.path(percentEncoded: false)

        guard parentPath != rootPath else {
            return "default"
        }

        let folderName: String
        if parentPath.hasPrefix(rootPath) {
            let relative = String(parentPath.dropFirst(rootPath.count))
            folderName = relative.split(separator: "/").first.map(String.init) ?? parentURL.lastPathComponent
        } else {
            folderName = parentURL.lastPathComponent
        }

        guard !folderName.isEmpty else { return "default" }

        // Handle URL-encoded workspace folder names such as `%2FUsers%2Fdev%2Ftokamak` -> `tokamak`.
        if let decoded = folderName.removingPercentEncoding, decoded != folderName {
            if let extracted = projectName(fromPath: decoded) {
                return extracted
            }
        }

        if folderName.hasPrefix("-") {
            let parts = folderName.split(separator: "-").filter { !$0.isEmpty }
            if let last = parts.last {
                return String(last)
            }
        }

        return folderName
    }

    private static func projectName(fromPath path: String?) -> String? {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let cleaned = raw.removingPercentEncoding ?? raw
        let last = URL(fileURLWithPath: cleaned).lastPathComponent
        return (last.isEmpty || last == "/") ? nil : last
    }

    private static func normalizedModelName(_ raw: String?) -> String {
        guard let raw else { return "unknown" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    private static func dateFromEpoch(_ value: Double) -> Date? {
        guard value.isFinite && value > 0 else { return nil }
        // Values >= 10_000_000_000 (~year 2286 in seconds, ~1970 in ms) are epoch milliseconds.
        let seconds = value >= 10_000_000_000 ? (value / 1_000.0) : value
        return Date(timeIntervalSince1970: seconds)
    }

    private static func hasNonWhitespaceBytes(_ data: Data) -> Bool {
        data.contains { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }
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
