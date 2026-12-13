import AppKit
import SwiftUI
import TokamakCore

struct SettingsView: View {
    @Bindable var settings: TokamakSettings

    private enum RefreshOption: Double, CaseIterable, Identifiable {
        case thirtySeconds = 30
        case sixtySeconds = 60
        case twoMinutes = 120
        case fiveMinutes = 300

        var id: Double { rawValue }

        var title: String {
            switch self {
            case .thirtySeconds: return "30s"
            case .sixtySeconds: return "60s"
            case .twoMinutes: return "2m"
            case .fiveMinutes: return "5m"
            }
        }

        static func nearest(to seconds: Double) -> RefreshOption {
            allCases.min { abs($0.rawValue - seconds) < abs($1.rawValue - seconds) } ?? .sixtySeconds
        }
    }

    private static let githubURL = URL(string: "https://github.com/kayne-lee/tokamak")!

    private var appVersion: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        switch (shortVersion, buildNumber) {
        case let (version?, build?) where !version.isEmpty && !build.isEmpty && version != build:
            return "\(version) (\(build))"
        case let (version?, _) where !version.isEmpty:
            return version
        default:
            return "0.1.0"
        }
    }

    private var refreshOptionBinding: Binding<RefreshOption> {
        Binding(
            get: { RefreshOption.nearest(to: settings.preferences.refreshIntervalSeconds) },
            set: { settings.preferences.refreshIntervalSeconds = $0.rawValue }
        )
    }

    private var notificationsBinding: Binding<Bool> {
        Binding(
            get: { settings.preferences.notificationsEnabled },
            set: { enabled in
                settings.preferences.notificationsEnabled = enabled
                if enabled {
                    Task {
                        _ = await NotificationDelivery.requestAuthorizationIfNeeded()
                    }
                }
            }
        )
    }

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            agentsTab
                .tabItem {
                    Label("Agents", systemImage: "cpu")
                }

            aboutTab
                .tabItem {
                    Label("About", systemImage: "info.circle")
                }
        }
        .frame(width: 500, height: 440)
        .onAppear {
            settings.refreshLaunchAtLoginStatus()
        }
    }

    private var generalTab: some View {
        Form {
            Section("Startup & Menu Bar") {
                Toggle("Launch at login", isOn: $settings.launchAtLogin)

                if let error = settings.launchAtLoginError, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("Show highest limit % in menu bar", isOn: $settings.preferences.showPercentInMenuBar)
            }

            Section("Alerts & Refresh") {
                Toggle("Threshold alert banners (80% & 95%)", isOn: notificationsBinding)

                Picker("Refresh interval", selection: refreshOptionBinding) {
                    ForEach(RefreshOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var agentsTab: some View {
        Form {
            Section("Tracked Agents") {
                ForEach(AgentKind.allCases) { agent in
                    agentConfigurationRow(for: agent)
                }
            }

            Section("Claude Code 5-Hour Budget") {
                HStack(spacing: 8) {
                    Text("Token budget")
                    Spacer()
                    TextField(
                        "5000000",
                        value: $settings.preferences.claudeFiveHourBudget,
                        format: .number
                    )
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 130)
                    .accessibilityLabel("Claude Code 5-hour token budget")

                    Text(TokenFormatter.compact(settings.preferences.claudeFiveHourBudget))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(minWidth: 46, alignment: .trailing)
                }

                Text("Claude Code logs do not report rate-limit percentages. Tokamak compares rolling 5-hour tokens against this budget.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func agentConfigurationRow(for agent: AgentKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: agentEnabledBinding(for: agent)) {
                Label(agent.displayName, systemImage: agent.symbolName)
            }

            HStack(spacing: 6) {
                TextField(
                    abbreviatedPath(for: agent.defaultLogDirectory),
                    text: customPathBinding(for: agent)
                )
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .disabled(!settings.isAgentEnabled(agent))
                .accessibilityLabel("\(agent.displayName) custom log directory")

                Button("Choose…") {
                    chooseDirectory(for: agent)
                }
                .controlSize(.small)
                .disabled(!settings.isAgentEnabled(agent))

                if !settings.customLogPath(for: agent).isEmpty {
                    Button {
                        settings.setCustomLogPath("", for: agent)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Reset to default log directory")
                    .accessibilityLabel("Reset \(agent.displayName) log directory")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var aboutTab: some View {
        VStack(spacing: 14) {
            Spacer()

            Image(systemName: "circle.circle")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text("Tokamak")
                    .font(.title2.weight(.semibold))

                Text("Version \(appVersion)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Text("A tokamak contains a fusion reaction.\nTokamak contains your token burn.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Link(destination: Self.githubURL) {
                Label("View on GitHub", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.link)
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func agentEnabledBinding(for agent: AgentKind) -> Binding<Bool> {
        Binding(
            get: { settings.isAgentEnabled(agent) },
            set: { settings.setAgentEnabled(agent, enabled: $0) }
        )
    }

    private func customPathBinding(for agent: AgentKind) -> Binding<String> {
        Binding(
            get: { settings.customLogPath(for: agent) },
            set: { settings.setCustomLogPath($0, for: agent) }
        )
    }

    private func abbreviatedPath(for url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let path = url.path(percentEncoded: false)
        if path.hasPrefix(home) {
            let suffix = path.dropFirst(home.count)
            return "~" + (suffix.hasPrefix("/") ? suffix : "/\(suffix)")
        }
        return path
    }

    private func chooseDirectory(for agent: AgentKind) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Select"
        panel.message = "Choose log directory for \(agent.displayName)"

        let currentURL = settings.resolvedLogDirectory(for: agent)
        if FileManager.default.fileExists(atPath: currentURL.path(percentEncoded: false)) {
            panel.directoryURL = currentURL
        }

        if panel.runModal() == .OK, let selected = panel.url {
            settings.setCustomLogPath(abbreviatedPath(for: selected), for: agent)
        }
    }
}
