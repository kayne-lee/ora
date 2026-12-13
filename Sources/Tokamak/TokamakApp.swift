import AppKit
import SwiftUI
import TokamakCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

@main
struct TokamakApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: UsageStore
    @State private var settings: TokamakSettings

    init() {
        let settings = TokamakSettings()
        let store = UsageStore(sources: Self.makeSources(settings))
        Self.applyDisplayPreferences(settings.preferences, to: store)

        let notifier = ThresholdNotifier()
        store.onSnapshotUpdated = { [weak settings] snapshot in
            let enabled = settings?.preferences.notificationsEnabled ?? false
            Task { _ = await notifier.evaluate(snapshot, enabled: enabled) }
        }

        store.start()
        _store = State(initialValue: store)
        _settings = State(initialValue: settings)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
                .onAppear {
                    let activeStore = store
                    appDelegate.onTerminate = { [weak activeStore] in
                        activeStore?.stop()
                    }
                }
        } label: {
            MenuBarLabelView(
                snapshot: store.snapshot,
                showPercent: store.showPercentInMenuBar
            )
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(settings: settings)
                .onChange(of: settings.preferences) { old, new in
                    Self.applyDisplayPreferences(new, to: store)
                    // Rebuilding sources drops their parse caches, so only do it when log inputs change.
                    if old.enabledAgents != new.enabledAgents
                        || old.customLogPaths != new.customLogPaths
                        || old.claudeFiveHourBudget != new.claudeFiveHourBudget {
                        store.updateSources(Self.makeSources(settings))
                    }
                }
        }
    }

    private static func applyDisplayPreferences(_ prefs: TokamakPreferences, to store: UsageStore) {
        store.showPercentInMenuBar = prefs.showPercentInMenuBar
        if store.refreshIntervalSeconds != prefs.refreshIntervalSeconds {
            store.refreshIntervalSeconds = prefs.refreshIntervalSeconds
        }
    }

    private static func makeSources(_ settings: TokamakSettings) -> [any UsageSource] {
        AgentKind.allCases.filter(settings.isAgentEnabled).map { agent -> any UsageSource in
            let dir = settings.resolvedLogDirectory(for: agent)
            switch agent {
            case .claudeCode:
                return ClaudeCodeSource(rootDirectory: dir, fiveHourTokenBudget: settings.preferences.claudeFiveHourBudget)
            case .codex: return CodexSource(rootDirectory: dir)
            case .gemini: return GeminiSource(rootDirectory: dir)
            case .grok: return GrokSource(rootDirectory: dir)
            case .opencode: return OpenCodeSource(rootDirectory: dir)
            }
        }
    }
}
