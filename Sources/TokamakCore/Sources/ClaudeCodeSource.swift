import Foundation

public actor ClaudeCodeSource: UsageSource {
    public static let defaultFiveHourTokenBudget = 5_000_000

    public nonisolated let agent: AgentKind = .claudeCode
    public nonisolated let rootDirectory: URL

    private var fiveHourTokenBudget: Int
    private let calendar: Calendar
    private var fileCache: [URL: CachedFileState] = [:]

    private struct CachedFileState {
        var offset: UInt64 = 0
        var fileIdentifier: UInt64?
        var modificationDate: Date?
        var fileSize: UInt64 = 0
        var recordsByKey: [String: ParsedUsageRecord] = [:]
        var nextSyntheticIndex: Int = 0
        var malformedLineCount: Int = 0
        var nonEmptyLineCount: Int = 0
    }

    private struct ParsedUsageRecord {
        var timestamp: Date
        var sessionId: String
        var projectName: String
        var model: String
        var tokens: TokenBreakdown
    }

    // Decodes ONLY metadata and token usage fields — never message content (PRD §7 Privacy).
    private struct RawLine: Decodable {
        let timestamp: String?
        let sessionId: String?
        let requestId: String?
        let cwd: String?
        let message: RawMessage?
    }

    private struct RawMessage: Decodable {
        let id: String?
        let model: String?
        let usage: RawUsage?
    }

    private struct RawUsage: Decodable {
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheCreationInputTokens: Int?
        let cacheReadInputTokens: Int?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
        }
    }

    public init(
        rootDirectory: URL = AgentKind.claudeCode.defaultLogDirectory,
        fiveHourTokenBudget: Int = ClaudeCodeSource.defaultFiveHourTokenBudget,
        calendar: Calendar = .current
    ) {
        self.rootDirectory = rootDirectory
        self.fiveHourTokenBudget = max(0, fiveHourTokenBudget)
        self.calendar = calendar
    }

    public func setFiveHourTokenBudget(_ budget: Int) {
        self.fiveHourTokenBudget = max(0, budget)
    }

    public func currentFiveHourTokenBudget() -> Int {
        fiveHourTokenBudget
    }

    public func load(since startDate: Date, now: Date = Date()) async -> AgentUsage {
        guard isInstalled() else {
            fileCache.removeAll()
            return .empty(agent: agent, isInstalled: false, now: now)
        }

        let fiveHourStart = now.addingTimeInterval(-5 * 3600)
        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: calendar)
        let scanCutoff = min(startDate, min(fiveHourStart, sevenDayStart))
        let upperBound = now.addingTimeInterval(60)

        let discoveredFiles = discoverJSONLFiles()
        let discoveredSet = Set(discoveredFiles.map(\.url))

        // Prune deleted files from incremental cache.
        fileCache = fileCache.filter { discoveredSet.contains($0.key) }

        let decoder = JSONDecoder()

        for file in discoveredFiles {
            if let mtime = file.modificationDate, mtime < scanCutoff {
                // File hasn't been touched since before our widest window.
                continue
            }
            updateCache(for: file, decoder: decoder)
        }

        // Deduplicate across files too (in case a message id appears across subagent/session logs).
        var deduplicated: [String: ParsedUsageRecord] = [:]
        var totalMalformed = 0
        var totalNonEmptyLines = 0

        for (_, state) in fileCache {
            totalMalformed += state.malformedLineCount
            totalNonEmptyLines += state.nonEmptyLineCount
            for (key, record) in state.recordsByKey {
                if let existing = deduplicated[key] {
                    if shouldReplace(existing: existing, with: record) {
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

        var fiveHourTokens = 0
        var oldestInFiveHourWindow: Date?

        let dailyCutoff = min(startDate, sevenDayStart)

        for record in deduplicated.values {
            guard record.timestamp <= upperBound else { continue }

            if record.timestamp >= dailyCutoff {
                let dayKey = calendar.startOfDay(for: record.timestamp)
                dailyTokens[dayKey, default: .zero] += record.tokens
            }

            if record.timestamp >= fiveHourStart {
                fiveHourTokens += record.tokens.totalTokens
                if let currentOldest = oldestInFiveHourWindow {
                    if record.timestamp < currentOldest {
                        oldestInFiveHourWindow = record.timestamp
                    }
                } else {
                    oldestInFiveHourWindow = record.timestamp
                }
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

        var rateLimits: [RateLimitWindow] = []
        if fiveHourTokenBudget > 0 && fiveHourTokens > 0 {
            let percent = (Double(fiveHourTokens) * 100.0) / Double(fiveHourTokenBudget)
            let resetsAt = oldestInFiveHourWindow?.addingTimeInterval(5 * 3600)
            rateLimits.append(
                RateLimitWindow(
                    id: "claude-5h",
                    label: "5h window",
                    usedPercent: percent,
                    windowMinutes: 300,
                    resetsAt: resetsAt,
                    isEstimated: true
                )
            )
        }

        let formatWarning: String?
        if totalMalformed > 0 && deduplicated.isEmpty && totalNonEmptyLines > 0 {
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
        var state = fileCache[file.url] ?? CachedFileState()

        if let cachedMtime = state.modificationDate,
           let currentMtime = file.modificationDate,
           cachedMtime == currentMtime,
           state.fileSize == file.fileSize,
           state.offset == file.fileSize {
            return
        }

        guard let readResult = try? IncrementalLineReader.readNewLines(
            from: file.url,
            startingAt: state.offset,
            previousFileIdentifier: state.fileIdentifier
        ) else {
            return
        }

        if readResult.didReset {
            state.recordsByKey.removeAll()
            state.nextSyntheticIndex = 0
            state.malformedLineCount = 0
            state.nonEmptyLineCount = 0
        }

        let fallbackProject = Self.projectName(fromFolderOf: file.url, rootDirectory: rootDirectory)
        let fallbackSession = file.url.deletingPathExtension().lastPathComponent

        for line in readResult.lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            state.nonEmptyLineCount += 1

            guard let data = trimmed.data(using: .utf8),
                  let raw = try? decoder.decode(RawLine.self, from: data) else {
                state.malformedLineCount += 1
                continue
            }

            guard let usage = raw.message?.usage else {
                continue
            }

            let tokens = TokenBreakdown(
                inputTokens: usage.inputTokens ?? 0,
                outputTokens: usage.outputTokens ?? 0,
                cacheCreationTokens: usage.cacheCreationInputTokens ?? 0,
                cacheReadTokens: usage.cacheReadInputTokens ?? 0
            )
            guard tokens.totalTokens > 0 else { continue }

            guard let tsString = raw.timestamp,
                  let timestamp = TimestampParser.parseISO8601(tsString) else {
                state.malformedLineCount += 1
                continue
            }

            let dedupKey: String
            if let messageID = raw.message?.id, !messageID.isEmpty {
                dedupKey = "msg:\(messageID)"
            } else if let requestID = raw.requestId, !requestID.isEmpty {
                dedupKey = "req:\(requestID)"
            } else {
                dedupKey = "line:\(file.url.path(percentEncoded: false)):\(state.nextSyntheticIndex)"
                state.nextSyntheticIndex += 1
            }

            let projectName: String
            if let cwd = raw.cwd, !cwd.isEmpty {
                let last = URL(fileURLWithPath: cwd).lastPathComponent
                projectName = last.isEmpty ? fallbackProject : last
            } else {
                projectName = fallbackProject
            }

            let model = Self.normalizedModelName(raw.message?.model)
            let sessionId = (raw.sessionId?.isEmpty == false ? raw.sessionId! : fallbackSession)

            let record = ParsedUsageRecord(
                timestamp: timestamp,
                sessionId: sessionId,
                projectName: projectName,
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

        state.offset = readResult.newOffset
        state.fileIdentifier = readResult.fileIdentifier
        state.modificationDate = file.modificationDate
        state.fileSize = readResult.fileSize
        fileCache[file.url] = state
    }

    private func shouldReplace(existing: ParsedUsageRecord, with candidate: ParsedUsageRecord) -> Bool {
        if candidate.tokens.outputTokens != existing.tokens.outputTokens {
            return candidate.tokens.outputTokens > existing.tokens.outputTokens
        }
        if candidate.tokens.totalTokens != existing.tokens.totalTokens {
            return candidate.tokens.totalTokens > existing.tokens.totalTokens
        }
        return candidate.timestamp >= existing.timestamp
    }

    private static func normalizedModelName(_ raw: String?) -> String {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "unknown"
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func projectName(fromFolderOf fileURL: URL, rootDirectory: URL) -> String {
        let rootPath = rootDirectory.standardizedFileURL.path(percentEncoded: false)
        let filePath = fileURL.standardizedFileURL.path(percentEncoded: false)
        let relative = filePath.hasPrefix(rootPath) ? String(filePath.dropFirst(rootPath.count)) : fileURL.deletingLastPathComponent().lastPathComponent
        let firstComponent = relative.split(separator: "/").first.map(String.init) ?? fileURL.deletingLastPathComponent().lastPathComponent

        if firstComponent.hasPrefix("-") {
            let parts = firstComponent.split(separator: "-").filter { !$0.isEmpty }
            if let last = parts.last {
                return String(last)
            }
        }
        return firstComponent.isEmpty ? "default" : firstComponent
    }
}
