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
    @State private var accounts = AccountStore()

    init() {
        let settings = TokamakSettings()
        let store = UsageStore(providers: [], accounts: [])
        Self.applyDisplayPreferences(settings.preferences, to: store)

        store.start()
        _store = State(initialValue: store)
        _settings = State(initialValue: settings)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store, onConnectAccount: {})
                .onAppear {
                    let activeStore = store
                    appDelegate.onTerminate = { [weak activeStore] in
                        activeStore?.stop()
                    }
                }
        } label: {
            Text("Tokamak")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsRootView(settings: settings, accounts: accounts, providers: [])
                .onChange(of: settings.preferences) { _, new in
                    Self.applyDisplayPreferences(new, to: store)
                }
        }
    }

    private static func applyDisplayPreferences(_ prefs: TokamakPreferences, to store: UsageStore) {
        store.showPercentInMenuBar = prefs.showPercentInMenuBar
        if store.refreshIntervalSeconds != prefs.refreshIntervalSeconds {
            store.refreshIntervalSeconds = prefs.refreshIntervalSeconds
        }
    }
}
