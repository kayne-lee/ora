import Foundation
import Testing
@testable import TokamakCore

@Suite("UsageModelTests")
struct UsageModelTests {
    @Test("TokenBreakdown sums all four token categories and clamps negatives")
    func tokenBreakdownAddition() {
        let a = TokenBreakdown(inputTokens: 100, outputTokens: 50, cacheCreationTokens: 20, cacheReadTokens: 30)
        let b = TokenBreakdown(inputTokens: -10, outputTokens: 25, cacheCreationTokens: 0, cacheReadTokens: 75)
        let combined = a + b

        #expect(a.totalTokens == 200)
        #expect(b.inputTokens == 0)
        #expect(b.totalTokens == 100)
        #expect(combined.totalTokens == 300)
        #expect(combined.inputTokens == 100)
        #expect(combined.outputTokens == 75)
        #expect(combined.cacheReadTokens == 105)
    }

    @Test("LimitSeverity thresholds match 80% warning and 95% critical")
    func limitSeverityThresholds() {
        #expect(LimitSeverity.from(usedPercent: 0) == .normal)
        #expect(LimitSeverity.from(usedPercent: 79.9) == .normal)
        #expect(LimitSeverity.from(usedPercent: 80.0) == .warning)
        #expect(LimitSeverity.from(usedPercent: 94.9) == .warning)
        #expect(LimitSeverity.from(usedPercent: 95.0) == .critical)
        #expect(LimitSeverity.from(usedPercent: 120.0) == .critical)
    }

    @Test("UsageRange computes calendar start dates for today, 7d, and 30d")
    func usageRangeStartDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 30))!

        let todayStart = UsageRange.today.startDate(relativeTo: now, calendar: calendar)
        let sevenDayStart = UsageRange.sevenDays.startDate(relativeTo: now, calendar: calendar)
        let thirtyDayStart = UsageRange.thirtyDays.startDate(relativeTo: now, calendar: calendar)

        #expect(calendar.dateComponents([.year, .month, .day, .hour], from: todayStart) == DateComponents(year: 2026, month: 12, day: 13, hour: 0))
        #expect(calendar.dateComponents([.year, .month, .day], from: sevenDayStart) == DateComponents(year: 2026, month: 12, day: 7))
        #expect(calendar.dateComponents([.year, .month, .day], from: thirtyDayStart) == DateComponents(year: 2026, month: 11, day: 14))
    }

    @Test("UsageSnapshot hides uninstalled agents and computes max limit severity")
    func snapshotVisibilityAndSeverity() {
        let installedClaude = AgentUsage(
            agent: .claudeCode,
            isInstalled: true,
            tokens: TokenBreakdown(inputTokens: 1000),
            rateLimits: [RateLimitWindow(id: "5h", label: "5h window", usedPercent: 82, windowMinutes: 300)]
        )
        let uninstalledGemini = AgentUsage(
            agent: .gemini,
            isInstalled: false,
            rateLimits: [RateLimitWindow(id: "5h", label: "5h", usedPercent: 99, windowMinutes: 300)]
        )
        let snapshot = UsageSnapshot(range: .today, agents: [installedClaude, uninstalledGemini])

        #expect(snapshot.visibleAgents.count == 1)
        #expect(snapshot.highestLimitPercent == 82)
        #expect(snapshot.overallSeverity == .warning)
    }

    @Test("TokenFormatter formats compact numbers and estimated currency")
    func tokenFormatting() {
        #expect(TokenFormatter.compact(0) == "0")
        #expect(TokenFormatter.compact(999) == "999")
        #expect(TokenFormatter.compact(1_200) == "1.2K")
        #expect(TokenFormatter.compact(310_000) == "310K")
        #expect(TokenFormatter.compact(1_240_000) == "1.2M")
        #expect(TokenFormatter.currency(4.1) == "~$4.10")
    }

    @Test("All five supported agents expose display names, symbols, and default directories")
    func supportedAgentsMetadata() {
        #expect(AgentKind.allCases == [.claudeCode, .codex, .gemini, .grok, .opencode])
        #expect(AgentKind.grok.displayName == "Grok")
        #expect(AgentKind.opencode.displayName == "OpenCode")
        #expect(AgentKind.grok.defaultLogDirectory.path.hasSuffix("/.grok"))
        #expect(AgentKind.opencode.defaultLogDirectory.path.hasSuffix("/.local/share/opencode"))
    }
}
