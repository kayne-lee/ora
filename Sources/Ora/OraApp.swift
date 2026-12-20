import AppKit
import ServiceManagement
import SwiftUI
import OraCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?
    var onReopen: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Start at login, but only for the installed copy, not dev builds. Turn off in System Settings > Login Items.
        if Bundle.main.bundlePath.hasPrefix("/Applications/"), SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
    }

    // Clicking the Dock icon, or opening Ora again from Launchpad, Spotlight or Finder: show Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        onReopen?()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

/// Keeps the store in step with the connected accounts; lives in the always-present menu bar label.
private struct MenuBarLabelHost: View {
    let store: UsageStore
    let accounts: AccountStore
    let appDelegate: AppDelegate
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        MenuBarLabelView(dashboard: store.dashboard)
            .onChange(of: accounts.accounts) { _, new in store.updateAccounts(new) }
            // The label is always on screen, so it is where the delegate gets a way to open Settings.
            .onAppear {
                appDelegate.onReopen = {
                    NSApp.activate()
                    openSettings()
                }
            }
    }
}

private struct PopoverHost: View {
    let store: UsageStore
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        PopoverView(store: store, onConnectAccount: {
            NSApp.activate()
            openSettings()
        })
    }
}

@main
struct OraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: UsageStore
    @State private var settings: OraSettings
    @State private var accounts: AccountStore
    private let providers: [any AccountUsageProvider]

    init() {
        let providers: [any AccountUsageProvider] = [
            ClaudeUsageProvider(), CodexUsageProvider(), AgyUsageProvider(), GrokUsageProvider(), OpenCodeUsageProvider(),
        ]
        let settings = OraSettings()
        if settings.preferences.notificationsEnabled {
            // Re-register at launch so a rebuilt bundle still appears in Notifications.
            Task { _ = await NotificationDelivery.requestAuthorizationIfNeeded() }
        }
        let accounts = AccountStore()
        let store = UsageStore(providers: providers, accounts: accounts.accounts)
        Self.applyDisplayPreferences(settings.preferences, to: store)

        let notifier = ThresholdNotifier()
        store.onDashboardUpdated = { dashboard in
            Task { @MainActor in
                await notifier.evaluate(dashboard, enabled: settings.preferences.notificationsEnabled)
            }
        }

        store.start()
        Task { @MainActor in
            await runFirstLaunchDiscovery(store: accounts, providers: providers)
            store.updateAccounts(accounts.accounts)
        }

        self.providers = providers
        _store = State(initialValue: store)
        _settings = State(initialValue: settings)
        _accounts = State(initialValue: accounts)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverHost(store: store)
                .onAppear {
                    let activeStore = store
                    appDelegate.onTerminate = { [weak activeStore] in
                        activeStore?.stop()
                    }
                }
        } label: {
            MenuBarLabelHost(store: store, accounts: accounts, appDelegate: appDelegate)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsRootView(settings: settings, accounts: accounts, providers: providers, dashboard: store.dashboard)
                // In the Dock and app switcher only while Settings is open; a background menu bar app otherwise.
                .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate() }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
                .onChange(of: settings.preferences) { _, new in
                    Self.applyDisplayPreferences(new, to: store)
                }
        }
    }

    private static func applyDisplayPreferences(_ prefs: OraPreferences, to store: UsageStore) {
        if store.refreshIntervalSeconds != prefs.refreshIntervalSeconds {
            store.refreshIntervalSeconds = prefs.refreshIntervalSeconds
        }
    }
}
