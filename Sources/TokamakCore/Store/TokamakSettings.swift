import Foundation
import Observation
import ServiceManagement

public struct TokamakPreferences: Codable, Sendable, Equatable {
    public static let minRefreshIntervalSeconds: Double = 10
    public static let maxRefreshIntervalSeconds: Double = 600
    public static let defaultRefreshIntervalSeconds: Double = 60
    public static let defaultClaudeFiveHourBudget: Int = 5_000_000

    public var showPercentInMenuBar: Bool
    public var refreshIntervalSeconds: Double
    public var enabledAgents: Set<AgentKind>
    public var customLogPaths: [AgentKind: String]
    public var claudeFiveHourBudget: Int
    public var notificationsEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case showPercentInMenuBar
        case refreshIntervalSeconds
        case enabledAgents
        case customLogPaths
        case claudeFiveHourBudget
        case notificationsEnabled
    }

    public init(
        showPercentInMenuBar: Bool = true,
        refreshIntervalSeconds: Double = TokamakPreferences.defaultRefreshIntervalSeconds,
        enabledAgents: Set<AgentKind> = Set(AgentKind.allCases),
        customLogPaths: [AgentKind: String] = [:],
        claudeFiveHourBudget: Int = TokamakPreferences.defaultClaudeFiveHourBudget,
        notificationsEnabled: Bool = false
    ) {
        self.showPercentInMenuBar = showPercentInMenuBar
        self.refreshIntervalSeconds = Self.clampRefreshInterval(refreshIntervalSeconds)
        self.enabledAgents = enabledAgents
        self.customLogPaths = customLogPaths
        self.claudeFiveHourBudget = max(0, claudeFiveHourBudget)
        self.notificationsEnabled = notificationsEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let showPercent = try container.decodeIfPresent(Bool.self, forKey: .showPercentInMenuBar) ?? true
        let refresh = try container.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds) ?? Self.defaultRefreshIntervalSeconds

        let enabled: Set<AgentKind>
        if let rawAgents = try container.decodeIfPresent([String].self, forKey: .enabledAgents) {
            enabled = Set(rawAgents.compactMap(AgentKind.init(rawValue:)))
        } else {
            enabled = Set(AgentKind.allCases)
        }

        var paths: [AgentKind: String] = [:]
        if let rawPaths = try container.decodeIfPresent([String: String].self, forKey: .customLogPaths) {
            for (rawAgent, path) in rawPaths {
                if let agent = AgentKind(rawValue: rawAgent) {
                    paths[agent] = path
                }
            }
        }

        let budget = try container.decodeIfPresent(Int.self, forKey: .claudeFiveHourBudget) ?? Self.defaultClaudeFiveHourBudget
        let notifications = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? false

        self.init(
            showPercentInMenuBar: showPercent,
            refreshIntervalSeconds: refresh,
            enabledAgents: enabled,
            customLogPaths: paths,
            claudeFiveHourBudget: budget,
            notificationsEnabled: notifications
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(showPercentInMenuBar, forKey: .showPercentInMenuBar)
        try container.encode(Self.clampRefreshInterval(refreshIntervalSeconds), forKey: .refreshIntervalSeconds)
        try container.encode(enabledAgents.map(\.rawValue).sorted(), forKey: .enabledAgents)

        var rawPaths: [String: String] = [:]
        for (agent, path) in customLogPaths {
            rawPaths[agent.rawValue] = path
        }
        try container.encode(rawPaths, forKey: .customLogPaths)
        try container.encode(max(0, claudeFiveHourBudget), forKey: .claudeFiveHourBudget)
        try container.encode(notificationsEnabled, forKey: .notificationsEnabled)
    }

    public func sanitized() -> TokamakPreferences {
        TokamakPreferences(
            showPercentInMenuBar: showPercentInMenuBar,
            refreshIntervalSeconds: refreshIntervalSeconds,
            enabledAgents: enabledAgents,
            customLogPaths: customLogPaths,
            claudeFiveHourBudget: claudeFiveHourBudget,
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

    public func resolvedLogDirectory(for agent: AgentKind) -> URL {
        guard let rawPath = preferences.customLogPaths[agent] else {
            return agent.defaultLogDirectory
        }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return agent.defaultLogDirectory
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        if trimmed == "~" {
            return home.standardizedFileURL
        }
        if trimmed.hasPrefix("~/") {
            let relative = String(trimmed.dropFirst(2))
            return home.appendingPathComponent(relative, isDirectory: true).standardizedFileURL
        }
        if trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }

        return URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
    }

    public func isAgentEnabled(_ agent: AgentKind) -> Bool {
        preferences.enabledAgents.contains(agent)
    }

    public func setAgentEnabled(_ agent: AgentKind, enabled: Bool) {
        if enabled {
            preferences.enabledAgents.insert(agent)
        } else {
            preferences.enabledAgents.remove(agent)
        }
    }

    public func customLogPath(for agent: AgentKind) -> String {
        preferences.customLogPaths[agent] ?? ""
    }

    public func setCustomLogPath(_ path: String, for agent: AgentKind) {
        if path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            preferences.customLogPaths.removeValue(forKey: agent)
        } else {
            preferences.customLogPaths[agent] = path
        }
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
