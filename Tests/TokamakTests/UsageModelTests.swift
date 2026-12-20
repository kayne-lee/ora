import Foundation
import Testing
@testable import TokamakCore

private struct StubUsageSource: UsageSource {
    let agent: AgentKind = .claudeCode
    let rootDirectory: URL

    func load(since startDate: Date, now: Date) async -> AgentUsage {
        .empty(agent: agent, isInstalled: isInstalled(), now: now)
    }
}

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

    @Test("TokenBreakdown saturates instead of trapping on huge token counts")
    func tokenBreakdownSaturates() {
        let huge = TokenBreakdown(inputTokens: .max, outputTokens: .max, cacheCreationTokens: 1, cacheReadTokens: 1)
        #expect(huge.totalTokens == .max)
        #expect((huge + huge).inputTokens == .max)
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

    @Test("RateLimitWindow clamps negative, overflowing, NaN, and infinite values")
    func rateLimitWindowClamping() {
        let nanWindow = RateLimitWindow(id: "nan", label: "5h", usedPercent: .nan, windowMinutes: -5)
        let negWindow = RateLimitWindow(id: "neg", label: "5h", usedPercent: -15, windowMinutes: 300)
        let posInfWindow = RateLimitWindow(id: "inf", label: "5h", usedPercent: .infinity, windowMinutes: 300)
        let negInfWindow = RateLimitWindow(id: "ninf", label: "5h", usedPercent: -.infinity, windowMinutes: 300)
        let highWindow = RateLimitWindow(id: "high", label: "5h", usedPercent: 145, windowMinutes: 300)

        #expect(nanWindow.usedPercent == 0.0)
        #expect(nanWindow.windowMinutes == 0)
        #expect(negWindow.usedPercent == 0.0)
        #expect(posInfWindow.usedPercent == 100.0)
        #expect(negInfWindow.usedPercent == 0.0)
        #expect(highWindow.usedPercent == 100.0)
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

    @Test("UsageSnapshot combinedDailyTotals zero-fills, aggregates visible agents, and handles midnight DST")
    func combinedDailyTotalsAndMidnightDST() {
        var havana = Calendar(identifier: .gregorian)
        havana.timeZone = TimeZone(identifier: "America/Havana")!
        // 2026-03-08 is Cuba DST spring-forward at midnight (00:00 -> 01:00)
        let dstDay = havana.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!
        let priorDay = havana.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 14))!
        let outOfWindow = havana.date(from: DateComponents(year: 2026, month: 2, day: 1, hour: 12))!

        let claude = AgentUsage(
            agent: .claudeCode,
            isInstalled: true,
            dailyTotals: [
                DailyUsage(date: priorDay, tokens: TokenBreakdown(inputTokens: 500)),
                DailyUsage(date: dstDay, tokens: TokenBreakdown(inputTokens: 300)),
                DailyUsage(date: outOfWindow, tokens: TokenBreakdown(inputTokens: 999))
            ]
        )
        let codex = AgentUsage(
            agent: .codex,
            isInstalled: true,
            dailyTotals: [
                DailyUsage(date: priorDay, tokens: TokenBreakdown(outputTokens: 200))
            ]
        )
        let hidden = AgentUsage(
            agent: .gemini,
            isInstalled: false,
            dailyTotals: [
                DailyUsage(date: dstDay, tokens: TokenBreakdown(inputTokens: 10_000))
            ]
        )

        let snapshot = UsageSnapshot(range: .sevenDays, agents: [claude, codex, hidden], updatedAt: dstDay)
        let totals = snapshot.combinedDailyTotals(days: 7, now: dstDay, calendar: havana)

        #expect(totals.count == 7)
        #expect(totals[5].tokens.totalTokens == 700)
        #expect(totals[6].tokens.totalTokens == 300)
        #expect(totals[0].tokens.totalTokens == 0)
        #expect(snapshot.combinedDailyTotals(days: 0, now: dstDay, calendar: havana).count == 1)

        // UsageRange.sevenDays startDate on DST day should also land on midnight of prior day
        let start = UsageRange.sevenDays.startDate(relativeTo: dstDay, calendar: havana)
        #expect(havana.component(.hour, from: start) == 0)
    }

    @Test("TokenFormatter formats compact numbers and boundary rounding accurately")
    func tokenFormatting() {
        #expect(TokenFormatter.compact(-5) == "0")
        #expect(TokenFormatter.compact(0) == "0")
        #expect(TokenFormatter.compact(999) == "999")
        #expect(TokenFormatter.compact(1_200) == "1.2K")
        #expect(TokenFormatter.compact(9_999) == "10K")
        #expect(TokenFormatter.compact(10_000) == "10K")
        #expect(TokenFormatter.compact(10_500) == "10.5K")
        #expect(TokenFormatter.compact(310_000) == "310K")
        #expect(TokenFormatter.compact(999_500) == "1.0M")
        #expect(TokenFormatter.compact(999_999) == "1.0M")
        #expect(TokenFormatter.compact(1_240_000) == "1.2M")
        #expect(TokenFormatter.compact(1_000_000_000) == "1.0B")

        #expect(TokenFormatter.currency(4.1) == "~$4.10")
        #expect(TokenFormatter.currency(-2.5) == "~$0.00")
        #expect(TokenFormatter.currency(.nan) == "~$0.00")
        #expect(TokenFormatter.currency(.infinity) == "~$0.00")
    }

    @Test("UsageSnapshot supports Codable round-trip")
    func snapshotCodableRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_797_120_000)
        let original = UsageSnapshot(
            range: .sevenDays,
            agents: [
                AgentUsage(
                    agent: .claudeCode,
                    isInstalled: true,
                    tokens: TokenBreakdown(inputTokens: 100, outputTokens: 50, cacheCreationTokens: 10, cacheReadTokens: 20),
                    sessionCount: 2,
                    rateLimits: [RateLimitWindow(id: "5h", label: "5h window", usedPercent: 42.5, windowMinutes: 300, resetsAt: now)],
                    topProjects: [ProjectUsage(name: "tokamak", tokens: TokenBreakdown(inputTokens: 100), sessionCount: 2)],
                    topModels: [ModelUsage(model: "claude-opus-5-5", tokens: TokenBreakdown(inputTokens: 100), messageCount: 5)],
                    dailyTotals: [DailyUsage(date: now, tokens: TokenBreakdown(inputTokens: 100))],
                    malformedLineCount: 1,
                    formatWarning: nil,
                    lastUpdated: now,
                    estimatedCostUSD: 1.25
                )
            ],
            updatedAt: now
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(UsageSnapshot.self, from: data)
        #expect(decoded == original)
    }

    @Test("UsageSource.isInstalled checks directory existence and rejects files or missing paths")
    func usageSourceIsInstalled() throws {
        let tempBase = FileManager.default.temporaryDirectory.appendingPathComponent("tokamak-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBase, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let fileURL = tempBase.appendingPathComponent("not-a-dir.txt")
        try Data("hi".utf8).write(to: fileURL)
        let missingURL = tempBase.appendingPathComponent("does-not-exist", isDirectory: true)

        #expect(StubUsageSource(rootDirectory: tempBase).isInstalled() == true)
        #expect(StubUsageSource(rootDirectory: fileURL).isInstalled() == false)
        #expect(StubUsageSource(rootDirectory: missingURL).isInstalled() == false)
    }

    @Test("All five supported agents expose display names, symbols, and default directories")
    func supportedAgentsMetadata() {
        #expect(AgentKind.allCases == [.claudeCode, .codex, .gemini, .grok, .opencode])
        #expect(AgentKind.grok.displayName == "Grok")
        #expect(AgentKind.opencode.displayName == "OpenCode")
        #expect(AgentKind.grok.defaultLogDirectory.path(percentEncoded: false).hasSuffix("/.grok/"))
        #expect(AgentKind.opencode.defaultLogDirectory.path(percentEncoded: false).hasSuffix("/.local/share/opencode/"))
    }
}

@Suite("RateLimitWindow.projectedRunOut")
struct ProjectedRunOutTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A 5-hour window that started `elapsedMinutes` ago.
    private func window(used: Double, elapsedMinutes: Double, windowMinutes: Int = 300) -> RateLimitWindow {
        let resetsAt = now.addingTimeInterval(Double(windowMinutes) * 60 - elapsedMinutes * 60)
        return RateLimitWindow(id: "w", label: "5-hour", usedPercent: used, windowMinutes: windowMinutes, resetsAt: resetsAt)
    }

    @Test func fastPaceRunsOutBeforeReset() {
        // 50% used in 60 min: the other 50% goes in another 60 min, well before the reset 4 h away.
        #expect(window(used: 50, elapsedMinutes: 60).projectedRunOut(now: now) == now.addingTimeInterval(3600))
    }

    @Test func slowPaceLastsUntilReset() {
        // 20% used in 150 min: would take 600 more min, past the reset in 150.
        #expect(window(used: 20, elapsedMinutes: 150).projectedRunOut(now: now) == nil)
    }

    @Test func tooEarlyInWindow() {
        // 20 min into a 300 min window is under 10%.
        #expect(window(used: 40, elapsedMinutes: 20).projectedRunOut(now: now) == nil)
    }

    @Test func nothingToProject() {
        #expect(window(used: 0, elapsedMinutes: 60).projectedRunOut(now: now) == nil)
        #expect(window(used: 100, elapsedMinutes: 60).projectedRunOut(now: now) == nil)
        #expect(RateLimitWindow(id: "w", label: "x", usedPercent: 50, windowMinutes: 300).projectedRunOut(now: now) == nil)
        #expect(window(used: 50, elapsedMinutes: 60, windowMinutes: 0).projectedRunOut(now: now) == nil)
    }
}
