import Foundation
import Testing
@testable import TokamakCore

@Suite("SettingsTests")
struct SettingsTests {
    // MARK: - TokamakSettings

    @Test("TokamakSettings persists preferences in isolated UserDefaults and clamps invalid bounds")
    @MainActor
    func settingsPersistenceAndClamping() {
        let test = TestDefaults()
        defer { test.remove() }
        let defaults = test.defaults

        let settings = TokamakSettings(userDefaults: defaults)
        #expect(settings.preferences.refreshIntervalSeconds == 60)
        #expect(settings.preferences.notificationsEnabled == false)

        settings.preferences.refreshIntervalSeconds = 5 // should clamp to 10
        #expect(settings.preferences.refreshIntervalSeconds == 10)

        settings.preferences.refreshIntervalSeconds = 999 // should clamp to 600
        #expect(settings.preferences.refreshIntervalSeconds == 600)

        settings.preferences.refreshIntervalSeconds = 120
        settings.preferences.notificationsEnabled = true

        // Reload in a fresh instance backed by the same suite
        let reloaded = TokamakSettings(userDefaults: defaults)
        #expect(reloaded.preferences.refreshIntervalSeconds == 120)
        #expect(reloaded.preferences.notificationsEnabled == true)
    }

    @Test("TokamakSettings loads old preferences that still contain showPercentInMenuBar")
    @MainActor
    func legacyPreferencesDecode() throws {
        let test = TestDefaults()
        defer { test.remove() }
        let legacy = #"{"showPercentInMenuBar":false,"refreshIntervalSeconds":120,"notificationsEnabled":true}"#
        test.defaults.set(Data(legacy.utf8), forKey: TokamakSettings.preferencesStorageKey)

        let settings = TokamakSettings(userDefaults: test.defaults)
        #expect(settings.preferences.refreshIntervalSeconds == 120)
        #expect(settings.preferences.notificationsEnabled == true)
    }

    @Test("TokamakSettings launchAtLogin handles unpackaged execution without crashing")
    @MainActor
    func launchAtLoginDoesNotCrashUnpackaged() {
        let test = TestDefaults()
        defer { test.remove() }
        let defaults = test.defaults

        let settings = TokamakSettings(userDefaults: defaults)
        let initial = settings.launchAtLogin
        settings.launchAtLogin = false
        settings.refreshLaunchAtLoginStatus()
        #expect(initial == false || initial == true)
    }
}
