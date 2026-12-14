import Foundation
import Observation
import ServiceManagement

public struct TokamakPreferences: Codable, Sendable, Equatable {
    public static let minRefreshIntervalSeconds: Double = 10
    public static let maxRefreshIntervalSeconds: Double = 600
    public static let defaultRefreshIntervalSeconds: Double = 60

    public var showPercentInMenuBar: Bool
    public var refreshIntervalSeconds: Double
    public var notificationsEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case showPercentInMenuBar
        case refreshIntervalSeconds
        case notificationsEnabled
    }

    public init(
        showPercentInMenuBar: Bool = true,
        refreshIntervalSeconds: Double = TokamakPreferences.defaultRefreshIntervalSeconds,
        notificationsEnabled: Bool = false
    ) {
        self.showPercentInMenuBar = showPercentInMenuBar
        self.refreshIntervalSeconds = Self.clampRefreshInterval(refreshIntervalSeconds)
        self.notificationsEnabled = notificationsEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let showPercent = try container.decodeIfPresent(Bool.self, forKey: .showPercentInMenuBar) ?? true
        let refresh = try container.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds) ?? Self.defaultRefreshIntervalSeconds

        let notifications = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? false

        self.init(
            showPercentInMenuBar: showPercent,
            refreshIntervalSeconds: refresh,
            notificationsEnabled: notifications
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(showPercentInMenuBar, forKey: .showPercentInMenuBar)
        try container.encode(Self.clampRefreshInterval(refreshIntervalSeconds), forKey: .refreshIntervalSeconds)
        try container.encode(notificationsEnabled, forKey: .notificationsEnabled)
    }

    public func sanitized() -> TokamakPreferences {
        TokamakPreferences(
            showPercentInMenuBar: showPercentInMenuBar,
            refreshIntervalSeconds: refreshIntervalSeconds,
            notificationsEnabled: notificationsEnabled
        )
    }

    public static func clampRefreshInterval(_ value: Double) -> Double {
        guard value.isFinite else { return defaultRefreshIntervalSeconds }
        return min(max(value, minRefreshIntervalSeconds), maxRefreshIntervalSeconds)
    }
}

@MainActor
@Observable
public final class TokamakSettings {
    public static let preferencesStorageKey = "tokamak.preferences.v1"

    public var preferences: TokamakPreferences {
        didSet {
            let clamped = preferences.sanitized()
            if clamped != preferences {
                preferences = clamped
                return
            }
            savePreferences()
        }
    }

    public private(set) var launchAtLoginError: String?

    private var _launchAtLogin: Bool = false

    @ObservationIgnored
    private let userDefaults: UserDefaults

    @ObservationIgnored
    private let storageKey: String

    public init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = TokamakSettings.preferencesStorageKey
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey

        if
            let data = userDefaults.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode(TokamakPreferences.self, from: data)
        {
            self.preferences = decoded.sanitized()
        } else {
            self.preferences = TokamakPreferences()
        }

        self._launchAtLogin = Self.readLaunchAtLoginStatus()
    }

    public var launchAtLogin: Bool {
        get { _launchAtLogin }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                launchAtLoginError = nil
            } catch {
                launchAtLoginError = error.localizedDescription
            }
            refreshLaunchAtLoginStatus()
        }
    }

    public func refreshLaunchAtLoginStatus() {
        _launchAtLogin = Self.readLaunchAtLoginStatus()
    }

    public func resetToDefaults() {
        preferences = TokamakPreferences()
    }

    private func savePreferences() {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        userDefaults.set(data, forKey: storageKey)
    }

    private static func readLaunchAtLoginStatus() -> Bool {
        SMAppService.mainApp.status == .enabled
    }
}
