import Foundation
import Testing
@testable import TokamakCore

private actor AlertCollector {
    private(set) var alerts: [ThresholdAlert] = []

    func append(_ alert: ThresholdAlert) {
        alerts.append(alert)
    }

    func snapshot() -> [ThresholdAlert] {
        alerts
    }
}

@Suite("SettingsTests")
struct SettingsTests {
    // MARK: - TokamakSettings

    @Test("TokamakSettings persists preferences in isolated UserDefaults and clamps invalid bounds")
    @MainActor
    func settingsPersistenceAndClamping() {
        let suiteName = "tokamak.tests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TokamakSettings(userDefaults: defaults)
        #expect(settings.preferences.showPercentInMenuBar == true)
        #expect(settings.preferences.refreshIntervalSeconds == 60)
        #expect(settings.preferences.enabledAgents == Set(AgentKind.allCases))
        #expect(settings.preferences.customLogPaths.isEmpty)
        #expect(settings.preferences.claudeFiveHourBudget == 5_000_000)
        #expect(settings.preferences.notificationsEnabled == false)

        settings.preferences.showPercentInMenuBar = false
        settings.preferences.refreshIntervalSeconds = 5 // should clamp to 10
        #expect(settings.preferences.refreshIntervalSeconds == 10)

        settings.preferences.refreshIntervalSeconds = 999 // should clamp to 600
        #expect(settings.preferences.refreshIntervalSeconds == 600)

        settings.preferences.refreshIntervalSeconds = 120
        settings.preferences.claudeFiveHourBudget = -100 // should clamp to 0
        #expect(settings.preferences.claudeFiveHourBudget == 0)

        settings.preferences.claudeFiveHourBudget = 7_500_000
        settings.preferences.notificationsEnabled = true
        settings.setAgentEnabled(.grok, enabled: false)
        settings.setCustomLogPath("~/custom-claude", for: .claudeCode)

        // Reload in a fresh instance backed by the same suite
        let reloaded = TokamakSettings(userDefaults: defaults)
        #expect(reloaded.preferences.showPercentInMenuBar == false)
        #expect(reloaded.preferences.refreshIntervalSeconds == 120)
        #expect(reloaded.preferences.claudeFiveHourBudget == 7_500_000)
        #expect(reloaded.preferences.notificationsEnabled == true)
        #expect(reloaded.isAgentEnabled(.grok) == false)
        #expect(reloaded.isAgentEnabled(.claudeCode) == true)
        #expect(reloaded.customLogPath(for: .claudeCode) == "~/custom-claude")
    }

    @Test("TokamakSettings resolves tilde paths, absolute paths, and defaults")
    @MainActor
    func settingsPathResolution() {
        let suiteName = "tokamak.tests.paths.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TokamakSettings(userDefaults: defaults)
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL

        // Default fallback when unset
        #expect(settings.resolvedLogDirectory(for: .codex) == AgentKind.codex.defaultLogDirectory)

        // Tilde expansion for ~/subpath
        settings.setCustomLogPath("~/logs/claude-alt", for: .claudeCode)
        let expectedClaude = home.appendingPathComponent("logs/claude-alt", isDirectory: true).standardizedFileURL
        #expect(settings.resolvedLogDirectory(for: .claudeCode) == expectedClaude)

        // Bare tilde
        settings.setCustomLogPath("~", for: .gemini)
        #expect(settings.resolvedLogDirectory(for: .gemini) == home)

        // Absolute path
        settings.setCustomLogPath("/tmp/tokamak-custom-grok", for: .grok)
        #expect(settings.resolvedLogDirectory(for: .grok) == URL(fileURLWithPath: "/tmp/tokamak-custom-grok", isDirectory: true).standardizedFileURL)

        // Clearing back to whitespace falls back to default
        settings.setCustomLogPath("   ", for: .claudeCode)
        #expect(settings.resolvedLogDirectory(for: .claudeCode) == AgentKind.claudeCode.defaultLogDirectory)
    }

    @Test("TokamakSettings launchAtLogin handles unpackaged execution without crashing")
    @MainActor
    func launchAtLoginDoesNotCrashUnpackaged() {
        let suiteName = "tokamak.tests.launch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TokamakSettings(userDefaults: defaults)
        let initial = settings.launchAtLogin
        settings.launchAtLogin = false
        settings.refreshLaunchAtLoginStatus()
        #expect(initial == false || initial == true)
    }

    // MARK: - ThresholdNotifier

    @Test("ThresholdNotifier fires once per crossing, escalates 80% -> 95%, and resets below 80%")
    func thresholdNotifierLifecycle() async {
        let collector = AlertCollector()
        let notifier = ThresholdNotifier { alert in
            await collector.append(alert)
        }

        // Below 80%: no alert
        let below = makeSnapshot(agent: .codex, usedPercent: 72.0, windowLabel: "5h")
        let emitted0 = await notifier.evaluate(below)
        #expect(emitted0.isEmpty)

        // Crosses into warning (>=80%): fires once
        let warn82 = makeSnapshot(agent: .codex, usedPercent: 82.0, windowLabel: "5h")
        let emitted1 = await notifier.evaluate(warn82)
        #expect(emitted1.count == 1)
        #expect(emitted1[0].agent == .codex)
        #expect(emitted1[0].severity == .warning)
        #expect(emitted1[0].usedPercent == 82.0)
        #expect(emitted1[0].windowLabel == "5h")
        #expect(emitted1[0].title.contains("Codex"))
        #expect(emitted1[0].body.contains("82%"))

        // Repeated refreshes while still in warning: deduplicated (no spam)
        let warn88 = makeSnapshot(agent: .codex, usedPercent: 88.0, windowLabel: "5h")
        let emitted2 = await notifier.evaluate(warn88)
        #expect(emitted2.isEmpty)

        // Escalates into critical (>=95%): fires critical alert
        let crit96 = makeSnapshot(agent: .codex, usedPercent: 96.0, windowLabel: "5h")
        let emitted3 = await notifier.evaluate(crit96)
        #expect(emitted3.count == 1)
        #expect(emitted3[0].severity == .critical)
        #expect(emitted3[0].usedPercent == 96.0)
        #expect(emitted3[0].body.contains("96%"))

        // Repeated critical refreshes: deduplicated
        let crit99 = makeSnapshot(agent: .codex, usedPercent: 99.0, windowLabel: "5h")
        let emitted4 = await notifier.evaluate(crit99)
        #expect(emitted4.isEmpty)

        // Dipping to 85% (still >=80%) does NOT re-trigger warning
        let dip85 = makeSnapshot(agent: .codex, usedPercent: 85.0, windowLabel: "5h")
        let emitted5 = await notifier.evaluate(dip85)
        #expect(emitted5.isEmpty)

        // Dropping below 80% resets state cleanly
        let normal40 = makeSnapshot(agent: .codex, usedPercent: 40.0, windowLabel: "5h")
        let emitted6 = await notifier.evaluate(normal40)
        #expect(emitted6.isEmpty)

        // Crossing back into >=80% after reset fires again
        let warn81Again = makeSnapshot(agent: .codex, usedPercent: 81.0, windowLabel: "5h")
        let emitted7 = await notifier.evaluate(warn81Again)
        #expect(emitted7.count == 1)
        #expect(emitted7[0].severity == .warning)

        let delivered = await collector.snapshot()
        #expect(delivered.count == 3)
        #expect(delivered.map(\.severity) == [.warning, .critical, .warning])
    }

    @Test("ThresholdNotifier handles direct jump to critical, uninstalled agents, and disabled flag")
    func thresholdNotifierEdgeCases() async {
        let collector = AlertCollector()
        let notifier = ThresholdNotifier { alert in
            await collector.append(alert)
        }

        let snapshot = UsageSnapshot(
            range: .today,
            agents: [
                AgentUsage(
                    agent: .claudeCode,
                    isInstalled: true,
                    rateLimits: [
                        RateLimitWindow(id: "5h", label: "5h window", usedPercent: 97.5, windowMinutes: 300)
                    ]
                ),
                AgentUsage(
                    agent: .gemini,
                    isInstalled: false,
                    rateLimits: [
                        RateLimitWindow(id: "5h", label: "5h", usedPercent: 99.0, windowMinutes: 300)
                    ]
                )
            ]
        )

        // When disabled, emits nothing and does not record state
        let disabledResult = await notifier.evaluate(snapshot, enabled: false)
        #expect(disabledResult.isEmpty)

        // When enabled, emits critical directly for installed Claude only
        let enabledResult = await notifier.evaluate(snapshot, enabled: true)
        #expect(enabledResult.count == 1)
        #expect(enabledResult[0].agent == .claudeCode)
        #expect(enabledResult[0].severity == .critical)

        let delivered = await collector.snapshot()
        #expect(delivered.count == 1)
    }

    private func makeSnapshot(agent: AgentKind, usedPercent: Double, windowLabel: String) -> UsageSnapshot {
        UsageSnapshot(
            range: .today,
            agents: [
                AgentUsage(
                    agent: agent,
                    isInstalled: true,
                    rateLimits: [
                        RateLimitWindow(id: windowLabel, label: windowLabel, usedPercent: usedPercent, windowMinutes: 300)
                    ]
                )
            ]
        )
    }
}
