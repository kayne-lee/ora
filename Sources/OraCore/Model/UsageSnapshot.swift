import Foundation

public enum AgentKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case claudeCode = "claude_code"
    case codex = "codex"
    case gemini = "gemini"
    case grok = "grok"
    case opencode = "opencode"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini CLI"
        case .grok: return "Grok"
        case .opencode: return "OpenCode"
        }
    }

    public var symbolName: String {
        switch self {
        case .claudeCode: return "sparkles"
        case .codex: return "terminal"
        case .gemini: return "diamond"
        case .grok: return "bolt.circle"
        case .opencode: return "chevron.left.forwardslash.chevron.right"
        }
    }

    public var defaultLogDirectory: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .claudeCode:
            return home.appendingPathComponent(".claude/projects", isDirectory: true)
        case .codex:
            return home.appendingPathComponent(".codex/sessions", isDirectory: true)
        case .gemini:
            return home.appendingPathComponent(".gemini/tmp", isDirectory: true)
        case .grok:
            return home.appendingPathComponent(".grok", isDirectory: true)
        case .opencode:
            return home.appendingPathComponent(".local/share/opencode", isDirectory: true)
        }
    }
}

public enum UsageRange: String, CaseIterable, Codable, Sendable, Identifiable {
    case today
    case sevenDays
    case thirtyDays

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .today: return "Today"
        case .sevenDays: return "7d"
        case .thirtyDays: return "30d"
        }
    }

    public var dayCount: Int {
        switch self {
        case .today: return 1
        case .sevenDays: return 7
        case .thirtyDays: return 30
        }
    }

    public func startDate(relativeTo now: Date = Date(), calendar: Calendar = .current) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        switch self {
        case .today:
            return startOfToday
        case .sevenDays:
            guard let date = calendar.date(byAdding: .day, value: -6, to: startOfToday) else {
                return startOfToday
            }
            return calendar.startOfDay(for: date)
        case .thirtyDays:
            guard let date = calendar.date(byAdding: .day, value: -29, to: startOfToday) else {
                return startOfToday
            }
            return calendar.startOfDay(for: date)
        }
    }
}

public enum LimitSeverity: Int, Comparable, Codable, Sendable {
    case normal = 0
    case warning = 1
    case critical = 2

    public static func < (lhs: LimitSeverity, rhs: LimitSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public static func from(usedPercent: Double) -> LimitSeverity {
        if usedPercent >= 95.0 {
            return .critical
        } else if usedPercent >= 80.0 {
            return .warning
        } else {
            return .normal
        }
    }
}

public struct TokenBreakdown: Codable, Sendable, Equatable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheCreationTokens: Int
    public var cacheReadTokens: Int

    public static let zero = TokenBreakdown()

    public init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheCreationTokens: Int = 0,
        cacheReadTokens: Int = 0
    ) {
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.cacheCreationTokens = max(0, cacheCreationTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
    }

    public var totalTokens: Int {
        inputTokens.saturatingAdd(outputTokens).saturatingAdd(cacheCreationTokens).saturatingAdd(cacheReadTokens)
    }

    public static func + (lhs: TokenBreakdown, rhs: TokenBreakdown) -> TokenBreakdown {
        TokenBreakdown(
            inputTokens: lhs.inputTokens.saturatingAdd(rhs.inputTokens),
            outputTokens: lhs.outputTokens.saturatingAdd(rhs.outputTokens),
            cacheCreationTokens: lhs.cacheCreationTokens.saturatingAdd(rhs.cacheCreationTokens),
            cacheReadTokens: lhs.cacheReadTokens.saturatingAdd(rhs.cacheReadTokens)
        )
    }

    public static func += (lhs: inout TokenBreakdown, rhs: TokenBreakdown) {
        lhs = lhs + rhs
    }
}

public struct RateLimitWindow: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var usedPercent: Double
    public var windowMinutes: Int
    public var resetsAt: Date?
    public var isEstimated: Bool

    public init(
        id: String,
        label: String,
        usedPercent: Double,
        windowMinutes: Int,
        resetsAt: Date? = nil,
        isEstimated: Bool = false
    ) {
        self.id = id
        self.label = label
        self.usedPercent = usedPercent.isNaN ? 0.0 : min(max(usedPercent, 0.0), 100.0)
        self.windowMinutes = max(0, windowMinutes)
        self.resetsAt = resetsAt
        self.isEstimated = isEstimated
    }

    public var severity: LimitSeverity {
        LimitSeverity.from(usedPercent: usedPercent)
    }

    /// When this window runs out at its average pace since it started, if that comes before it resets.
    public func projectedRunOut(now: Date) -> Date? {
        guard let resetsAt, resetsAt > now, windowMinutes > 0, usedPercent > 0, usedPercent < 100 else { return nil }
        let length = TimeInterval(windowMinutes) * 60
        let elapsed = now.timeIntervalSince(resetsAt.addingTimeInterval(-length))
        // Too early in the window for the pace to mean much.
        guard elapsed >= length * 0.1 else { return nil }
        let runOut = now.addingTimeInterval((100 - usedPercent) * elapsed / usedPercent)
        return runOut < resetsAt ? runOut : nil
    }
}

public struct ProjectUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var tokens: TokenBreakdown
    public var sessionCount: Int

    public init(name: String, tokens: TokenBreakdown, sessionCount: Int = 0) {
        self.name = name
        self.tokens = tokens
        self.sessionCount = max(0, sessionCount)
    }
}

public struct ModelUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { model }
    public var model: String
    public var tokens: TokenBreakdown
    public var messageCount: Int

    public init(model: String, tokens: TokenBreakdown, messageCount: Int = 0) {
        self.model = model
        self.tokens = tokens
        self.messageCount = max(0, messageCount)
    }
}

public struct DailyUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: Date { date }
    public var date: Date
    public var tokens: TokenBreakdown

    public init(date: Date, tokens: TokenBreakdown) {
        self.date = date
        self.tokens = tokens
    }
}

public struct AgentUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: AgentKind { agent }
    public var agent: AgentKind
    public var isInstalled: Bool
    public var tokens: TokenBreakdown
    public var sessionCount: Int
    public var rateLimits: [RateLimitWindow]
    public var topProjects: [ProjectUsage]
    public var topModels: [ModelUsage]
    public var dailyTotals: [DailyUsage]
    public var malformedLineCount: Int
    public var formatWarning: String?
    public var lastUpdated: Date
    public var estimatedCostUSD: Double?

    public init(
        agent: AgentKind,
        isInstalled: Bool,
        tokens: TokenBreakdown = .zero,
        sessionCount: Int = 0,
        rateLimits: [RateLimitWindow] = [],
        topProjects: [ProjectUsage] = [],
        topModels: [ModelUsage] = [],
        dailyTotals: [DailyUsage] = [],
        malformedLineCount: Int = 0,
        formatWarning: String? = nil,
        lastUpdated: Date = Date(),
        estimatedCostUSD: Double? = nil
    ) {
        self.agent = agent
        self.isInstalled = isInstalled
        self.tokens = tokens
        self.sessionCount = max(0, sessionCount)
        self.rateLimits = rateLimits
        self.topProjects = topProjects
        self.topModels = topModels
        self.dailyTotals = dailyTotals
        self.malformedLineCount = max(0, malformedLineCount)
        self.formatWarning = formatWarning
        self.lastUpdated = lastUpdated
        if let cost = estimatedCostUSD, cost.isFinite {
            self.estimatedCostUSD = max(0.0, cost)
        } else {
            self.estimatedCostUSD = nil
        }
    }

    public var hasActivity: Bool {
        tokens.totalTokens > 0 || sessionCount > 0 || !rateLimits.isEmpty
    }

    public var highestLimitPercent: Double? {
        rateLimits.map(\.usedPercent).max()
    }

    public var severity: LimitSeverity {
        guard let highest = highestLimitPercent else { return .normal }
        return LimitSeverity.from(usedPercent: highest)
    }

    /// Assumes `topModels` is sorted descending by usage.
    public var primaryModelName: String? {
        topModels.first?.model
    }

    public static func empty(agent: AgentKind, isInstalled: Bool, now: Date = Date()) -> AgentUsage {
        AgentUsage(agent: agent, isInstalled: isInstalled, lastUpdated: now)
    }
}

public struct UsageSnapshot: Codable, Sendable, Equatable {
    public var range: UsageRange
    public var agents: [AgentUsage]
    public var updatedAt: Date

    public init(
        range: UsageRange = .today,
        agents: [AgentUsage] = [],
        updatedAt: Date = Date()
    ) {
        self.range = range
        self.agents = agents
        self.updatedAt = updatedAt
    }

    public var visibleAgents: [AgentUsage] {
        agents.filter(\.isInstalled)
    }

    public var highestLimitPercent: Double? {
        visibleAgents.compactMap(\.highestLimitPercent).max()
    }

    public var overallSeverity: LimitSeverity {
        visibleAgents.map(\.severity).max() ?? .normal
    }

    public func combinedDailyTotals(days: Int = 7, now: Date = Date(), calendar: Calendar = .current) -> [DailyUsage] {
        let count = max(1, days)
        let startOfToday = calendar.startOfDay(for: now)
        var byDay: [Date: TokenBreakdown] = [:]

        for offset in (0..<count).reversed() {
            if let day = calendar.date(byAdding: .day, value: -offset, to: startOfToday) {
                byDay[calendar.startOfDay(for: day)] = .zero
            }
        }

        for agent in visibleAgents {
            for daily in agent.dailyTotals {
                let dayKey = calendar.startOfDay(for: daily.date)
                if byDay[dayKey] != nil {
                    byDay[dayKey, default: .zero] += daily.tokens
                }
            }
        }

        return byDay
            .map { DailyUsage(date: $0.key, tokens: $0.value) }
            .sorted { $0.date < $1.date }
    }
}

public enum TokenFormatter {
    public static func compact(_ count: Int) -> String {
        let value = max(0, count)
        if value < 1_000 {
            return "\(value)"
        }

        let units: [(threshold: Double, suffix: String)] = [
            (1_000.0, "K"),
            (1_000_000.0, "M"),
            (1_000_000_000.0, "B"),
            (1_000_000_000_000.0, "T")
        ]

        var unitIndex = 0
        while unitIndex + 1 < units.count && Double(value) >= units[unitIndex + 1].threshold {
            unitIndex += 1
        }

        var scaled = Double(value) / units[unitIndex].threshold
        if scaled >= 999.5 && unitIndex + 1 < units.count {
            unitIndex += 1
            scaled = Double(value) / units[unitIndex].threshold
        }

        return formatScaled(scaled, suffix: units[unitIndex].suffix)
    }

    public static func currency(_ usd: Double) -> String {
        let clamped = usd.isFinite ? max(0.0, usd) : 0.0
        return String(format: "~$%.2f", clamped)
    }

    private static func formatScaled(_ value: Double, suffix: String) -> String {
        if value >= 99.95 {
            return String(format: "%.0f%@", value.rounded(), suffix)
        }
        let rounded = (value * 10).rounded() / 10
        if rounded >= 10 && rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0f%@", rounded, suffix)
        }
        return String(format: "%.1f%@", rounded, suffix)
    }
}

public extension Int {
    /// Token counts come from untrusted logs; clamp instead of trapping on overflow.
    func saturatingAdd(_ other: Int) -> Int {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? (other > 0 ? .max : .min) : sum
    }
}
