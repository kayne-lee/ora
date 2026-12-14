#if DEBUG
import SwiftUI
import TokamakCore

/// Fake provider for previews: returns canned usage per account id; Claude discovery succeeds, others don't.
private struct FakeProvider: AccountUsageProvider {
    let service: AccountService
    let usages: [UUID: AccountUsage]

    func discover(configDirectory: String?) async -> DiscoveredLogin? {
        service == .claude ? DiscoveredLogin(email: "me@gmail.com", plan: "Pro") : nil
    }

    func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        usages[account.id] ?? AccountUsage(account: account, status: .unavailable("No data"), fetchedAt: now)
    }
}

@MainActor
enum PreviewFixtures {
    nonisolated static let now = Date()

    static let usages: [AccountUsage] = {
        func window(_ id: String, _ label: String, used: Double, minutes: Int, resetIn: TimeInterval) -> RateLimitWindow {
            RateLimitWindow(id: id, label: label, usedPercent: used, windowMinutes: minutes, resetsAt: now.addingTimeInterval(resetIn))
        }
        return [
            AccountUsage(
                account: ConnectedAccount(service: .claude, label: "Work"), email: "work@company.com", plan: "Max",
                windows: [window("5h", "5-hour", used: 88, minutes: 300, resetIn: 80 * 60),
                          window("7d", "Weekly", used: 42, minutes: 10_080, resetIn: 5 * 86_400)]),
            AccountUsage(
                account: ConnectedAccount(service: .claude, configDirectory: "~/.claude-personal", label: "Personal"),
                email: "me@gmail.com", plan: "Pro",
                windows: [window("5h", "5-hour", used: 16, minutes: 300, resetIn: 185 * 60),
                          window("7d", "Weekly", used: 9, minutes: 10_080, resetIn: 9 * 86_400)]),
            AccountUsage(
                account: ConnectedAccount(service: .codex), email: "me@gmail.com", plan: "Plus",
                windows: [window("5h", "5-hour", used: 26, minutes: 300, resetIn: 130 * 60),
                          window("7d", "Weekly", used: 97, minutes: 10_080, resetIn: 3 * 86_400)]),
            AccountUsage(
                account: ConnectedAccount(service: .gemini), email: "me@gmail.com",
                status: .signInAgain(hint: "Run agy login to sign in again")),
            AccountUsage(
                account: ConnectedAccount(service: .grok),
                status: .unavailable("Usage is managed by your team")),
        ]
    }()

    static let dashboard = UsageDashboard(accounts: usages, updatedAt: now)

    static var providers: [any AccountUsageProvider] {
        let byID = Dictionary(uniqueKeysWithValues: usages.map { ($0.id, $0) })
        return AccountService.allCases.map { FakeProvider(service: $0, usages: byID) }
    }

    static func store() -> UsageStore {
        UsageStore(providers: providers, accounts: usages.map(\.account), cache: nil)
    }

    static func accountStore() -> AccountStore {
        let suite = "tokamak.preview"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = AccountStore(userDefaults: defaults)
        usages.forEach { store.add($0.account) }
        return store
    }
}

private struct PopoverPreview: View {
    @State private var store = PreviewFixtures.store()
    var body: some View {
        PopoverView(store: store, onConnectAccount: {})
            .task { await store.refresh() }
    }
}

#Preview("Popover · Light") { PopoverPreview().preferredColorScheme(.light) }
#Preview("Popover · Dark") { PopoverPreview().preferredColorScheme(.dark) }
#Preview("Popover · Empty") {
    PopoverView(store: UsageStore(providers: [], accounts: [], cache: nil), onConnectAccount: {})
}
#Preview("Menu bar label") {
    MenuBarLabelView(dashboard: PreviewFixtures.dashboard, showPercent: true).padding()
}
#Preview("Settings · Light") {
    SettingsRootView(settings: TokamakSettings(), accounts: PreviewFixtures.accountStore(),
                     providers: PreviewFixtures.providers, dashboard: PreviewFixtures.dashboard)
        .preferredColorScheme(.light)
}
#Preview("Settings · Dark") {
    SettingsRootView(settings: TokamakSettings(), accounts: PreviewFixtures.accountStore(),
                     providers: PreviewFixtures.providers, dashboard: PreviewFixtures.dashboard)
        .preferredColorScheme(.dark)
}
#Preview("Add Account") {
    AddAccountSheet(accounts: PreviewFixtures.accountStore(), providers: PreviewFixtures.providers)
}
#endif
