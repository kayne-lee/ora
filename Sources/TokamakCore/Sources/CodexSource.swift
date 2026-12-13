import Foundation

public actor CodexSource: UsageSource {
    public nonisolated let agent: AgentKind = .codex
    public nonisolated let rootDirectory: URL

    private let calendar: Calendar
    private var fileCache: [URL: CachedFileState] = [:]

    private struct CachedFileState {
        var offset: UInt64 = 0
        var fileIdentifier: UInt64?
        var modificationDate: Date?
        var fileSize: UInt64 = 0
        var sessionId: String
        var projectName: String
        var currentModel: String
        var previousTotalUsage: RawTokenUsage?
        var records: [ParsedRecord] = []
        var rateLimitSnapshots: [RateLimitSnapshot] = []
        var malformedLineCount: Int = 0
        var nonEmptyLineCount: Int = 0
    }

    private struct ParsedRecord {
        let timestamp: Date
        let sessionId: String
        let projectName: String
        let model: String
        let tokens: TokenBreakdown
    }

    private struct RateLimitSnapshot {
        let timestamp: Date
        let primary: RawRateLimitWindow?
        let secondary: RawRateLimitWindow?
    }

    // Decodes ONLY envelope, metadata, token counts, and rate limits — never prompt/message content (PRD §7 Privacy).
    private struct RawEnvelope: Decodable {
        let timestamp: String?
        let type: String?
    }

    private struct RawSessionMetaEvent: Decodable {
        let payload: SessionMetaPayload?
    }

    private struct SessionMetaPayload: Decodable {
        let id: String?
        let cwd: String?
        let model: String?
        let modelProvider: String?

        enum CodingKeys: String, CodingKey {
            case id
            case cwd
            case model
            case modelProvider = "model_provider"
        }
    }

    private struct RawTurnContextEvent: Decodable {
        let payload: TurnContextPayload?
    }

    private struct TurnContextPayload: Decodable {
        let cwd: String?
        let model: String?
    }

    private struct RawEventMsgEnvelope: Decodable {
        let payload: EventMsgTypeOnly?
    }

    private struct EventMsgTypeOnly: Decodable {
        let type: String?
    }

    private struct RawTokenCountEvent: Decodable {
        let timestamp: String?
        let payload: TokenCountPayload?
    }

    private struct TokenCountPayload: Decodable {
        let info: RawTokenInfo?
        let rateLimits: RawRateLimits?

        enum CodingKeys: String, CodingKey {
            case info
            case rateLimits = "rate_limits"
        }
    }

    private struct RawTokenInfo: Decodable {
        let totalTokenUsage: RawTokenUsage?
        let lastTokenUsage: RawTokenUsage?

        enum CodingKeys: String, CodingKey {
            case totalTokenUsage = "total_token_usage"
            case lastTokenUsage = "last_token_usage"
        }
    }

    private struct RawTokenUsage: Decodable, Equatable {
        let inputTokens: Int?
        let cachedInputTokens: Int?
        let outputTokens: Int?
        let reasoningOutputTokens: Int?
        let totalTokens: Int?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case cachedInputTokens = "cached_input_tokens"
            case outputTokens = "output_tokens"
            case reasoningOutputTokens = "reasoning_output_tokens"
            case totalTokens = "total_tokens"
        }

        var hasTokenCounts: Bool {
            inputTokens != nil || outputTokens != nil
        }
    }

    private struct RawRateLimits: Decodable {
        let primary: RawRateLimitWindow?
        let secondary: RawRateLimitWindow?

        var hasAnyPercent: Bool {
            primary?.usedPercent != nil || secondary?.usedPercent != nil
        }
    }

    private struct RawRateLimitWindow: Decodable {
        let usedPercent: Double?
        let windowMinutes: Int?
        let resetsAt: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case windowMinutes = "window_minutes"
            case resetsAt = "resets_at"
        }
    }

    public init(
        rootDirectory: URL = AgentKind.codex.defaultLogDirectory,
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
        let weeklyWindowStart = now.addingTimeInterval(-7 * 86_400)
        let dailyCutoff = min(startDate, sevenDayStart)
        let scanCutoff = min(dailyCutoff, weeklyWindowStart)
        let upperBound = now.addingTimeInterval(60)

        let discoveredFiles = discoverJSONLFiles()
        let discoveredSet = Set(discoveredFiles.map(\.url))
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

        activeURLs.sort { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }

        var rangeTokens = TokenBreakdown.zero
        var rangeSessions: Set<String> = []
        var projectTokens: [String: TokenBreakdown] = [:]
        var projectSessions: [String: Set<String>] = [:]
        var modelTokens: [String: TokenBreakdown] = [:]
        var modelCounts: [String: Int] = [:]
        var dailyTokens: [Date: TokenBreakdown] = [:]

        var newestRateLimits: RateLimitSnapshot?
        var totalMalformed = 0
        var totalNonEmptyLines = 0
        var totalParsedRecords = 0

        for url in activeURLs {
            guard let state = fileCache[url] else { continue }
            totalMalformed += state.malformedLineCount
            totalNonEmptyLines += state.nonEmptyLineCount
            totalParsedRecords += state.records.count

            for snapshot in state.rateLimitSnapshots where snapshot.timestamp <= upperBound {
                if let current = newestRateLimits {
                    if snapshot.timestamp > current.timestamp {
                        newestRateLimits = snapshot
                    }
                } else {
                    newestRateLimits = snapshot
                }
            }

            for record in state.records {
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

        let rateLimits = Self.buildRateLimitWindows(from: newestRateLimits, now: now)

        let formatWarning: String?
        if totalMalformed > 0 && totalParsedRecords == 0 && rateLimits.isEmpty && totalNonEmptyLines > 0 {
            formatWarning = "Log format may have changed (\(totalMalformed) unreadable lines)"
        } else {
            formatWarning = nil
        }

        return AgentUsage(
            agent: agent,
            isInstalled: true,
            tokens: rangeTokens,
            sessionCount: rangeSessions.count,
            rateLimits: rateLimits,
            topProjects: topProjects,
            topModels: topModels,
            dailyTotals: dailyTotals,
            malformedLineCount: totalMalformed,
            formatWarning: formatWarning,
            lastUpdated: now
        )
    }

    private struct DiscoveredFile {
        let url: URL
        let modificationDate: Date?
        let fileSize: UInt64
    }

    private func discoverJSONLFiles() -> [DiscoveredFile] {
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
            guard fileURL.pathExtension == "jsonl" else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else {
                continue
            }
            results.append(
                DiscoveredFile(
                    url: fileURL,
                    modificationDate: values.contentModificationDate,
                    fileSize: UInt64(max(0, values.fileSize ?? 0))
                )
            )
        }
        return results
    }

    private func updateCache(for file: DiscoveredFile, decoder: JSONDecoder) {
        let fallbackSession = file.url.deletingPathExtension().lastPathComponent
        var state = fileCache[file.url] ?? CachedFileState(
            sessionId: fallbackSession,
            projectName: "default",
            currentModel: "codex"
        )

        let attrs = try? FileManager.default.attributesOfItem(atPath: file.url.path(percentEncoded: false))
        let currentIdentifier = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value

        let sameIdentifier = state.fileIdentifier != nil && state.fileIdentifier == currentIdentifier
        let sameMtime = state.modificationDate != nil && state.modificationDate == file.modificationDate

        if sameIdentifier && sameMtime && state.fileSize == file.fileSize && state.offset == file.fileSize {
            return
        }

        let inPlaceSameSizeOverwrite = sameIdentifier && !sameMtime && file.fileSize == state.offset && state.offset > 0

        guard let summary = try? IncrementalLineReader.forEachNewLine(
            from: file.url,
            startingAt: state.offset,
            previousFileIdentifier: state.fileIdentifier,
            forceReset: inPlaceSameSizeOverwrite,
            onReset: {
                state.sessionId = fallbackSession
                state.projectName = "default"
                state.currentModel = "codex"
                state.previousTotalUsage = nil
                state.records.removeAll()
                state.rateLimitSnapshots.removeAll()
                state.malformedLineCount = 0
                state.nonEmptyLineCount = 0
            },
            handler: { lineData in
                guard Self.hasNonWhitespaceBytes(lineData) else { return }
                state.nonEmptyLineCount += 1

                guard let envelope = try? decoder.decode(RawEnvelope.self, from: lineData) else {
                    state.malformedLineCount += 1
                    return
                }

                switch envelope.type {
                case "session_meta":
                    guard let event = try? decoder.decode(RawSessionMetaEvent.self, from: lineData) else {
                        state.malformedLineCount += 1
                        return
                    }
                    if let id = event.payload?.id, !id.isEmpty {
                        state.sessionId = id
                    }
                    if let cwd = event.payload?.cwd, let name = Self.projectName(fromCWD: cwd) {
                        state.projectName = name
                    }
                    if let model = event.payload?.model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                        state.currentModel = model
                    } else if let provider = event.payload?.modelProvider?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !provider.isEmpty,
                              state.currentModel == "codex" {
                        state.currentModel = provider
                    }

                case "turn_context":
                    guard let event = try? decoder.decode(RawTurnContextEvent.self, from: lineData) else {
                        state.malformedLineCount += 1
                        return
                    }
                    if let cwd = event.payload?.cwd, let name = Self.projectName(fromCWD: cwd) {
                        state.projectName = name
                    }
                    if let model = event.payload?.model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                        state.currentModel = model
                    }

                case "event_msg":
                    guard let msgEnv = try? decoder.decode(RawEventMsgEnvelope.self, from: lineData) else {
                        state.malformedLineCount += 1
                        return
                    }
                    guard msgEnv.payload?.type == "token_count" else { return }

                    guard let tokenEvent = try? decoder.decode(RawTokenCountEvent.self, from: lineData) else {
                        state.malformedLineCount += 1
                        return
                    }
                    guard let tsString = tokenEvent.timestamp,
                          let timestamp = TimestampParser.parseISO8601(tsString) else {
                        state.malformedLineCount += 1
                        return
                    }

                    if let limits = tokenEvent.payload?.rateLimits, limits.hasAnyPercent {
                        state.rateLimitSnapshots.append(
                            RateLimitSnapshot(
                                timestamp: timestamp,
                                primary: limits.primary,
                                secondary: limits.secondary
                            )
                        )
                    }

                    if let info = tokenEvent.payload?.info,
                       let delta = Self.extractDeltaTokens(info: info, previousTotal: &state.previousTotalUsage),
                       delta.totalTokens > 0 {
                        state.records.append(
                            ParsedRecord(
                                timestamp: timestamp,
                                sessionId: state.sessionId,
                                projectName: state.projectName,
                                model: state.currentModel,
                                tokens: delta
                            )
                        )
                    }

                default:
                    return
                }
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

    /// Computes per-event token delta from cumulative `total_token_usage` (falling back to `last_token_usage`),
    /// avoiding double-counting repeated snapshots and avoiding double-counting `cached_input_tokens`
    /// which Codex includes inside `input_tokens`.
    private static func extractDeltaTokens(
        info: RawTokenInfo,
        previousTotal: inout RawTokenUsage?
    ) -> TokenBreakdown? {
        if let currentTotal = info.totalTokenUsage, currentTotal.hasTokenCounts {
            defer { previousTotal = currentTotal }

            if let prev = previousTotal {
                let prevInput = max(0, prev.inputTokens ?? 0)
                let prevCached = min(prevInput, max(0, prev.cachedInputTokens ?? 0))
                let prevOutput = max(0, prev.outputTokens ?? 0)

                let currInput = max(0, currentTotal.inputTokens ?? 0)
                let currCached = min(currInput, max(0, currentTotal.cachedInputTokens ?? 0))
                let currOutput = max(0, currentTotal.outputTokens ?? 0)

                // Detect session reset/compaction where cumulative totals decreased.
                if currInput < prevInput || currOutput < prevOutput {
                    let fallback = (info.lastTokenUsage?.hasTokenCounts == true ? info.lastTokenUsage : nil) ?? currentTotal
                    return breakdown(from: fallback)
                }

                let deltaTotalInput = currInput - prevInput
                let deltaCached = min(deltaTotalInput, max(0, currCached - prevCached))
                let deltaNonCachedInput = max(0, deltaTotalInput - deltaCached)
                let deltaOutput = currOutput - prevOutput

                return TokenBreakdown(
                    inputTokens: deltaNonCachedInput,
                    outputTokens: deltaOutput,
                    cacheCreationTokens: 0,
                    cacheReadTokens: deltaCached
                )
            } else {
                let initial = (info.lastTokenUsage?.hasTokenCounts == true ? info.lastTokenUsage : nil) ?? currentTotal
                return breakdown(from: initial)
            }
        } else if let last = info.lastTokenUsage, last.hasTokenCounts {
            return breakdown(from: last)
        }
        return nil
    }

    private static func breakdown(from usage: RawTokenUsage) -> TokenBreakdown {
        let totalInput = max(0, usage.inputTokens ?? 0)
        let cached = min(totalInput, max(0, usage.cachedInputTokens ?? 0))
        let nonCachedInput = max(0, totalInput - cached)
        let output = max(0, usage.outputTokens ?? 0)
        return TokenBreakdown(
            inputTokens: nonCachedInput,
            outputTokens: output,
            cacheCreationTokens: 0,
            cacheReadTokens: cached
        )
    }

    private static func buildRateLimitWindows(from snapshot: RateLimitSnapshot?, now: Date) -> [RateLimitWindow] {
        guard let snapshot else { return [] }
        var windows: [RateLimitWindow] = []

        if let primary = snapshot.primary, let window = makeWindow(id: "codex-primary", raw: primary, defaultMinutes: 300, now: now) {
            windows.append(window)
        }
        if let secondary = snapshot.secondary, let window = makeWindow(id: "codex-secondary", raw: secondary, defaultMinutes: 10_080, now: now) {
            windows.append(window)
        }
        return windows
    }

    private static func makeWindow(
        id: String,
        raw: RawRateLimitWindow,
        defaultMinutes: Int,
        now: Date
    ) -> RateLimitWindow? {
        guard let usedPercent = raw.usedPercent else { return nil }
        let minutes = max(1, raw.windowMinutes ?? defaultMinutes)
        let label = formatWindowLabel(minutes: minutes)

        let rawResetDate = raw.resetsAt.flatMap { epoch -> Date? in
            guard epoch.isFinite && epoch > 0 else { return nil }
            return Date(timeIntervalSince1970: epoch)
        }

        if let resetDate = rawResetDate, resetDate <= now {
            return RateLimitWindow(
                id: id,
                label: label,
                usedPercent: 0.0,
                windowMinutes: minutes,
                resetsAt: nil,
                isEstimated: false
            )
        }

        return RateLimitWindow(
            id: id,
            label: label,
            usedPercent: usedPercent,
            windowMinutes: minutes,
            resetsAt: rawResetDate,
            isEstimated: false
        )
    }

    private static func formatWindowLabel(minutes: Int) -> String {
        switch minutes {
        case 300:
            return "5h"
        case 10_080:
            return "wk"
        default:
            if minutes % 1_440 == 0 {
                return "\(minutes / 1_440)d"
            } else if minutes % 60 == 0 {
                return "\(minutes / 60)h"
            } else {
                return "\(minutes)m"
            }
        }
    }

    private static func projectName(fromCWD cwd: String) -> String? {
        guard !cwd.isEmpty else { return nil }
        let last = URL(fileURLWithPath: cwd).lastPathComponent
        return (last.isEmpty || last == "/") ? nil : last
    }

    private static func hasNonWhitespaceBytes(_ data: Data) -> Bool {
        data.contains { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }
    }
}
