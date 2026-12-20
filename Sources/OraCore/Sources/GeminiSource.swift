import Foundation

public actor GeminiSource: UsageSource {
    public nonisolated let agent: AgentKind = .gemini
    public nonisolated let rootDirectory: URL

    private let calendar: Calendar
    private var fileCache: [URL: CachedFileState] = [:]

    private static let acceptedMessageTypes: Set<String> = ["gemini", "model", "assistant"]

    private struct CachedFileState {
        var offset: UInt64 = 0
        var fileIdentifier: UInt64?
        var modificationDate: Date?
        var fileSize: UInt64 = 0
        var recordsByKey: [String: ParsedUsageRecord] = [:]
        var nextSyntheticIndex: Int = 0
        var malformedCount: Int = 0
        var nonEmptyEntryCount: Int = 0
    }

    private struct ParsedUsageRecord {
        var timestamp: Date
        var sessionId: String
        var projectName: String
        var model: String
        var tokens: TokenBreakdown
    }

    private struct DiscoveredFile {
        let url: URL
        let isJSONL: Bool
        let modificationDate: Date?
        let fileSize: UInt64
        let fileIdentifier: UInt64?
    }

    // Decodes ONLY metadata and token usage fields — never message text/content (PRD §7 Privacy).
    private struct RawSessionOrMessage: Decodable {
        let sessionId: String?
        let projectHash: String?
        let cwd: String?
        let startTime: String?
        let lastUpdated: String?
        let messages: [LossyMessage]?

        // Single-message fields (used when a JSON/JSONL entry is a standalone message record)
        let id: String?
        let timestamp: String?
        let type: String?
        let role: String?
        let model: String?
        let tokens: RawGeminiTokens?
        let usageMetadata: RawUsageMetadata?
        let usageMetadataSnake: RawUsageMetadata?

        enum CodingKeys: String, CodingKey {
            case sessionId
            case projectHash
            case cwd
            case startTime
            case lastUpdated
            case messages
            case id
            case timestamp
            case type
            case role
            case model
            case tokens
            case usageMetadata
            case usageMetadataSnake = "usage_metadata"
        }

        var asSingleMessage: RawMessage {
            RawMessage(
                id: id,
                timestamp: timestamp,
                type: type,
                role: role,
                model: model,
                sessionId: sessionId,
                projectHash: projectHash,
                cwd: cwd,
                tokens: tokens,
                usageMetadata: usageMetadata,
                usageMetadataSnake: usageMetadataSnake
            )
        }
    }

    private enum LossyMessage: Decodable {
        case valid(RawMessage)
        case malformed

        init(from decoder: Decoder) {
            if let message = try? RawMessage(from: decoder) {
                self = .valid(message)
            } else {
                self = .malformed
            }
        }
    }

    private struct RawMessage: Decodable {
        let id: String?
        let timestamp: String?
        let type: String?
        let role: String?
        let model: String?
        let sessionId: String?
        let projectHash: String?
        let cwd: String?
        let tokens: RawGeminiTokens?
        let usageMetadata: RawUsageMetadata?
        let usageMetadataSnake: RawUsageMetadata?

        enum CodingKeys: String, CodingKey {
            case id
            case timestamp
            case type
            case role
            case model
            case sessionId
            case projectHash
            case cwd
            case tokens
            case usageMetadata
            case usageMetadataSnake = "usage_metadata"
        }
    }

    private struct RawGeminiTokens: Decodable {
        let input: Int?
        let output: Int?
        let cached: Int?
        let thoughts: Int?
        let tool: Int?
        let total: Int?
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let cachedContentTokenCount: Int?
        let thoughtsTokenCount: Int?
        let toolUsePromptTokenCount: Int?
        let totalTokenCount: Int?
    }

    private struct RawUsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let cachedContentTokenCount: Int?
        let thoughtsTokenCount: Int?
        let toolUsePromptTokenCount: Int?
        let totalTokenCount: Int?

        private enum CodingKeys: String, CodingKey {
            case promptTokenCount
            case candidatesTokenCount
            case cachedContentTokenCount
            case thoughtsTokenCount
            case toolUsePromptTokenCount
            case totalTokenCount
            case promptTokenCountSnake = "prompt_token_count"
            case candidatesTokenCountSnake = "candidates_token_count"
            case cachedContentTokenCountSnake = "cached_content_token_count"
            case thoughtsTokenCountSnake = "thoughts_token_count"
            case toolUsePromptTokenCountSnake = "tool_use_prompt_token_count"
            case totalTokenCountSnake = "total_token_count"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.promptTokenCount = try c.decodeIfPresent(Int.self, forKey: .promptTokenCount)
                ?? c.decodeIfPresent(Int.self, forKey: .promptTokenCountSnake)
            self.candidatesTokenCount = try c.decodeIfPresent(Int.self, forKey: .candidatesTokenCount)
                ?? c.decodeIfPresent(Int.self, forKey: .candidatesTokenCountSnake)
            self.cachedContentTokenCount = try c.decodeIfPresent(Int.self, forKey: .cachedContentTokenCount)
                ?? c.decodeIfPresent(Int.self, forKey: .cachedContentTokenCountSnake)
            self.thoughtsTokenCount = try c.decodeIfPresent(Int.self, forKey: .thoughtsTokenCount)
                ?? c.decodeIfPresent(Int.self, forKey: .thoughtsTokenCountSnake)
            self.toolUsePromptTokenCount = try c.decodeIfPresent(Int.self, forKey: .toolUsePromptTokenCount)
                ?? c.decodeIfPresent(Int.self, forKey: .toolUsePromptTokenCountSnake)
            self.totalTokenCount = try c.decodeIfPresent(Int.self, forKey: .totalTokenCount)
                ?? c.decodeIfPresent(Int.self, forKey: .totalTokenCountSnake)
        }
    }

    private struct SessionContext {
        let sessionId: String?
        let projectHash: String?
        let cwd: String?
        let model: String?
        let fallbackTimestamp: String?
        let fallbackProject: String
        let fallbackSession: String
        let filePath: String
    }

    public init(
        rootDirectory: URL = AgentKind.gemini.defaultLogDirectory,
        calendar: Calendar = .current
    ) {
        self.rootDirectory = rootDirectory
        self.calendar = calendar
    }

    public func load(since startDate: Date, now: Date = Date()) async -> AgentUsage {
        guard isInstalled() else {
            fileCache.removeAll()
            return .empty(agent: agent, isInstalled: false, now: now)
        }

        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: calendar)
        let scanCutoff = min(startDate, sevenDayStart)
        let upperBound = now.addingTimeInterval(60)

        let discoveredFiles = discoverSessionFiles()
        let discoveredSet = Set(discoveredFiles.map(\.url))

        // Prune deleted files from cache.
        fileCache = fileCache.filter { discoveredSet.contains($0.key) }

        let decoder = JSONDecoder()
        var activeURLs: [URL] = []

        for file in discoveredFiles {
            if let mtime = file.modificationDate, mtime < scanCutoff {
                continue
            }
            updateCache(for: file, decoder: decoder)
            activeURLs.append(file.url)
        }

        // Sort URLs deterministically before cross-file deduplication.
        activeURLs.sort { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }

        var deduplicated: [String: ParsedUsageRecord] = [:]
        var totalMalformed = 0
        var totalNonEmptyEntries = 0

        for url in activeURLs {
            guard let state = fileCache[url] else { continue }
            totalMalformed += state.malformedCount
            totalNonEmptyEntries += state.nonEmptyEntryCount
            for (key, record) in state.recordsByKey {
                if let existing = deduplicated[key] {
                    if Self.shouldReplace(existing: existing, with: record) {
                        deduplicated[key] = record
                    }
                } else {
                    deduplicated[key] = record
                }
            }
        }

        var rangeTokens = TokenBreakdown.zero
        var rangeSessions: Set<String> = []
        var projectTokens: [String: TokenBreakdown] = [:]
        var projectSessions: [String: Set<String>] = [:]
        var modelTokens: [String: TokenBreakdown] = [:]
        var modelCounts: [String: Int] = [:]
        var dailyTokens: [Date: TokenBreakdown] = [:]

        let dailyCutoff = min(startDate, sevenDayStart)

        for record in deduplicated.values {
            guard record.timestamp <= upperBound else { continue }

            if record.timestamp >= dailyCutoff {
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
        if totalMalformed > 0 && deduplicated.isEmpty && totalNonEmptyEntries > 0 {
            let noun = totalMalformed == 1 ? "entry" : "entries"
            formatWarning = "Log format may have changed (\(totalMalformed) unreadable \(noun))"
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

    private func discoverSessionFiles() -> [DiscoveredFile] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [DiscoveredFile] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "json" || ext == "jsonl" else { continue }
            // Skip Gemini CLI's prompt history log (contains no token usage).
            guard fileURL.lastPathComponent.lowercased() != "logs.json" else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else {
                continue
            }
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path(percentEncoded: false))
            let fileId = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value
            results.append(
                DiscoveredFile(
                    url: fileURL,
                    isJSONL: ext == "jsonl",
                    modificationDate: values.contentModificationDate,
                    fileSize: UInt64(max(0, values.fileSize ?? 0)),
                    fileIdentifier: fileId
                )
            )
        }
        return results
    }

    private func updateCache(for file: DiscoveredFile, decoder: JSONDecoder) {
        if file.isJSONL {
            updateJSONLCache(for: file, decoder: decoder)
        } else {
            updateJSONCache(for: file, decoder: decoder)
        }
    }

    private func updateJSONCache(for file: DiscoveredFile, decoder: JSONDecoder) {
        if let existing = fileCache[file.url] {
            let sameIdentifier = existing.fileIdentifier != nil && existing.fileIdentifier == file.fileIdentifier
            let sameMtime = existing.modificationDate != nil && existing.modificationDate == file.modificationDate
            if sameIdentifier && sameMtime && existing.fileSize == file.fileSize {
                return
            }
        }

        var state = CachedFileState(
            offset: file.fileSize,
            fileIdentifier: file.fileIdentifier,
            modificationDate: file.modificationDate,
            fileSize: file.fileSize
        )

        let data: Data
        do {
            // Read a safe in-memory copy rather than mmap (.mappedIfSafe) to avoid SIGBUS
            // if Gemini CLI truncates/rewrites the session file concurrently.
            data = try Data(contentsOf: file.url)
        } catch {
            if FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)) {
                state.malformedCount = 1
                state.nonEmptyEntryCount = 1
                fileCache[file.url] = state
            } else {
                fileCache.removeValue(forKey: file.url)
            }
            return
        }

        guard Self.hasNonWhitespaceBytes(data) else {
            fileCache[file.url] = state
            return
        }

        let fallbackProject = Self.projectName(fromFolderOf: file.url, rootDirectory: rootDirectory)
        let fallbackSession = file.url.deletingPathExtension().lastPathComponent
        let filePath = file.url.path(percentEncoded: false)

        if let decoded = try? decoder.decode(RawSessionOrMessage.self, from: data) {
            state.nonEmptyEntryCount += 1
            Self.ingestSessionOrMessage(
                decoded,
                fallbackProject: fallbackProject,
                fallbackSession: fallbackSession,
                filePath: filePath,
                into: &state
            )
        } else if let array = try? decoder.decode([LossyMessage].self, from: data) {
            state.nonEmptyEntryCount += max(1, array.count)
            let context = SessionContext(
                sessionId: nil,
                projectHash: nil,
                cwd: nil,
                model: nil,
                fallbackTimestamp: nil,
                fallbackProject: fallbackProject,
                fallbackSession: fallbackSession,
                filePath: filePath
            )
            for item in array {
                switch item {
                case .valid(let message):
                    Self.ingestMessage(message, context: context, into: &state)
                case .malformed:
                    state.malformedCount += 1
                }
            }
        } else {
            state.nonEmptyEntryCount += 1
            state.malformedCount += 1
        }

        fileCache[file.url] = state
    }

    private func updateJSONLCache(for file: DiscoveredFile, decoder: JSONDecoder) {
        var state = fileCache[file.url] ?? CachedFileState()

        let sameIdentifier = state.fileIdentifier != nil && state.fileIdentifier == file.fileIdentifier
        let sameMtime = state.modificationDate != nil && state.modificationDate == file.modificationDate

        if sameIdentifier && sameMtime && state.fileSize == file.fileSize && state.offset == file.fileSize {
            return
        }

        let inPlaceSameSizeOverwrite = sameIdentifier && !sameMtime && file.fileSize == state.offset && state.offset > 0

        let fallbackProject = Self.projectName(fromFolderOf: file.url, rootDirectory: rootDirectory)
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
                state.malformedCount = 0
                state.nonEmptyEntryCount = 0
            },
            handler: { lineData in
                guard Self.hasNonWhitespaceBytes(lineData) else { return }
                state.nonEmptyEntryCount += 1

                guard let decoded = try? decoder.decode(RawSessionOrMessage.self, from: lineData) else {
                    state.malformedCount += 1
                    return
                }

                Self.ingestSessionOrMessage(
                    decoded,
                    fallbackProject: fallbackProject,
                    fallbackSession: fallbackSession,
                    filePath: filePath,
                    into: &state
                )
            }
        ) else {
            return
        }

        state.offset = summary.newOffset
        state.fileIdentifier = summary.fileIdentifier
        state.modificationDate = file.modificationDate
        state.fileSize = summary.fileSize
        fileCache[file.url] = state
    }

    private static func ingestSessionOrMessage(
        _ decoded: RawSessionOrMessage,
        fallbackProject: String,
        fallbackSession: String,
        filePath: String,
        into state: inout CachedFileState
    ) {
        let context = SessionContext(
            sessionId: decoded.sessionId,
            projectHash: decoded.projectHash,
            cwd: decoded.cwd,
            model: decoded.model,
            fallbackTimestamp: decoded.lastUpdated ?? decoded.startTime,
            fallbackProject: fallbackProject,
            fallbackSession: fallbackSession,
            filePath: filePath
        )

        if let messages = decoded.messages {
            for item in messages {
                switch item {
                case .valid(let message):
                    ingestMessage(message, context: context, into: &state)
                case .malformed:
                    state.malformedCount += 1
                }
            }
        } else if decoded.tokens != nil || decoded.usageMetadata != nil || decoded.usageMetadataSnake != nil {
            ingestMessage(decoded.asSingleMessage, context: context, into: &state)
        }
    }

    private static func ingestMessage(
        _ message: RawMessage,
        context: SessionContext,
        into state: inout CachedFileState
    ) {
        if let rawType = (message.type ?? message.role)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawType.isEmpty,
           !acceptedMessageTypes.contains(rawType) {
            return
        }

        guard let tokens = extractTokens(from: message) else {
            return
        }
        guard tokens.totalTokens > 0 else {
            return
        }

        let timestamp: Date
        if let messageTS = message.timestamp {
            guard let parsed = TimestampParser.parseISO8601(messageTS) else {
                state.malformedCount += 1
                return
            }
            timestamp = parsed
        } else if let fallbackTS = context.fallbackTimestamp,
                  let parsed = TimestampParser.parseISO8601(fallbackTS) {
            timestamp = parsed
        } else {
            state.malformedCount += 1
            return
        }

        let explicitSession = firstNonEmpty(message.sessionId, context.sessionId)
        let dedupKey: String
        if let messageID = message.id?.trimmingCharacters(in: .whitespacesAndNewlines), !messageID.isEmpty {
            if let explicitSession {
                dedupKey = "msg:\(explicitSession):\(messageID)"
            } else {
                dedupKey = "msg:\(messageID)"
            }
        } else {
            dedupKey = "rec:\(context.filePath):\(state.nextSyntheticIndex)"
            state.nextSyntheticIndex += 1
        }

        let resolvedProject = resolveProjectName(
            cwd: message.cwd ?? context.cwd,
            folderProject: context.fallbackProject,
            projectHash: message.projectHash ?? context.projectHash
        )

        let sessionId = firstNonEmpty(message.sessionId, context.sessionId) ?? context.fallbackSession
        let model = normalizedModelName(message.model ?? context.model)

        let record = ParsedUsageRecord(
            timestamp: timestamp,
            sessionId: sessionId,
            projectName: resolvedProject,
            model: model,
            tokens: tokens
        )

        if let existing = state.recordsByKey[dedupKey] {
            if shouldReplace(existing: existing, with: record) {
                state.recordsByKey[dedupKey] = record
            }
        } else {
            state.recordsByKey[dedupKey] = record
        }
    }

    private static func extractTokens(from message: RawMessage) -> TokenBreakdown? {
        if let tokens = message.tokens {
            let breakdown = makeTokenBreakdown(
                rawInput: tokens.input ?? tokens.promptTokenCount ?? 0,
                output: tokens.output ?? tokens.candidatesTokenCount ?? 0,
                cached: tokens.cached ?? tokens.cachedContentTokenCount ?? 0,
                thoughts: tokens.thoughts ?? tokens.thoughtsTokenCount ?? 0,
                tool: tokens.tool ?? tokens.toolUsePromptTokenCount ?? 0,
                total: tokens.total ?? tokens.totalTokenCount ?? 0
            )
            if breakdown.totalTokens > 0 {
                return breakdown
            }
        }

        if let metadata = message.usageMetadata ?? message.usageMetadataSnake {
            return makeTokenBreakdown(
                rawInput: metadata.promptTokenCount ?? 0,
                output: metadata.candidatesTokenCount ?? 0,
                cached: metadata.cachedContentTokenCount ?? 0,
                thoughts: metadata.thoughtsTokenCount ?? 0,
                tool: metadata.toolUsePromptTokenCount ?? 0,
                total: metadata.totalTokenCount ?? 0
            )
        }

        return nil
    }

    /// Converts Gemini token counts into `TokenBreakdown`.
    ///
    /// In Gemini CLI logs (`tokens`) and Gemini API `usageMetadata`, `input` / `promptTokenCount`
    /// already includes `cached` / `cachedContentTokenCount`. To avoid double-counting when
    /// `TokenBreakdown.totalTokens` sums `inputTokens + outputTokens + cacheReadTokens`:
    /// - `nonCachedInput = cached <= rawInput ? (rawInput - cached) : rawInput`
    /// - `cacheReadTokens = cached`
    /// - `outputTokens = output + thoughts + tool`
    ///
    /// If all granular fields are absent or zero while `total` is positive, `total` is preserved
    /// in `inputTokens` so the record is not dropped.
    private static func makeTokenBreakdown(
        rawInput: Int,
        output: Int,
        cached: Int,
        thoughts: Int,
        tool: Int,
        total: Int
    ) -> TokenBreakdown {
        let clampedInput = max(0, rawInput)
        let clampedOutput = max(0, output)
        let clampedCached = max(0, cached)
        let clampedThoughts = max(0, thoughts)
        let clampedTool = max(0, tool)
        let clampedTotal = max(0, total)

        let nonCachedInput = clampedCached <= clampedInput ? (clampedInput - clampedCached) : clampedInput
        let combinedOutput = clampedOutput + clampedThoughts + clampedTool

        let breakdown = TokenBreakdown(
            inputTokens: nonCachedInput,
            outputTokens: combinedOutput,
            cacheCreationTokens: 0,
            cacheReadTokens: clampedCached
        )

        if breakdown.totalTokens == 0 && clampedTotal > 0 {
            return TokenBreakdown(inputTokens: clampedTotal)
        }
        return breakdown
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

    private static func hasNonWhitespaceBytes(_ data: Data) -> Bool {
        data.contains { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func normalizedModelName(_ raw: String?) -> String {
        firstNonEmpty(raw) ?? "unknown"
    }

    private static func projectName(fromFolderOf fileURL: URL, rootDirectory: URL) -> String {
        let rootPath = rootDirectory.standardizedFileURL.path(percentEncoded: false)
        let parentPath = fileURL.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false)
        guard parentPath != rootPath else {
            return ""
        }
        let relative = parentPath.hasPrefix(rootPath)
            ? String(parentPath.dropFirst(rootPath.count))
            : fileURL.deletingLastPathComponent().lastPathComponent
        let components = relative.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "chats" }
        return components.first ?? ""
    }

    private static func resolveProjectName(cwd: String?, folderProject: String, projectHash: String?) -> String {
        if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let last = URL(fileURLWithPath: cwd).lastPathComponent
            if !last.isEmpty && last != "/" {
                return last
            }
        }
        if !folderProject.isEmpty {
            return folderProject
        }
        if let hash = firstNonEmpty(projectHash) {
            return hash
        }
        return "default"
    }
}
