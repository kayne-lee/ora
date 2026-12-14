import Foundation
import Testing
@testable import TokamakCore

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
        #expect(settings.preferences.notificationsEnabled == false)

        settings.preferences.showPercentInMenuBar = false
        settings.preferences.refreshIntervalSeconds = 5 // should clamp to 10
        #expect(settings.preferences.refreshIntervalSeconds == 10)

        settings.preferences.refreshIntervalSeconds = 999 // should clamp to 600
        #expect(settings.preferences.refreshIntervalSeconds == 600)

        settings.preferences.refreshIntervalSeconds = 120
        settings.preferences.notificationsEnabled = true

        // Reload in a fresh instance backed by the same suite
        let reloaded = TokamakSettings(userDefaults: defaults)
        #expect(reloaded.preferences.showPercentInMenuBar == false)
        #expect(reloaded.preferences.refreshIntervalSeconds == 120)
        #expect(reloaded.preferences.notificationsEnabled == true)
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
}
