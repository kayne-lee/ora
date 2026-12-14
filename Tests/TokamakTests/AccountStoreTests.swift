import Foundation
import Testing
@testable import TokamakCore

@MainActor
@Suite("AccountStore")
struct AccountStoreTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "tokamak.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func addsAndPersists() {
        let defaults = makeDefaults()
        let store = AccountStore(userDefaults: defaults)
        #expect(store.add(ConnectedAccount(service: .claude)))
        #expect(AccountStore(userDefaults: defaults).accounts.count == 1)
    }

    @Test func refusesDuplicateLogin() {
        let store = AccountStore(userDefaults: makeDefaults())
        #expect(store.add(ConnectedAccount(service: .claude, configDirectory: nil)))
        #expect(!store.add(ConnectedAccount(service: .claude, configDirectory: "~/.claude")))
    }

    @Test func allowsSecondFolder() {
        let store = AccountStore(userDefaults: makeDefaults())
        #expect(store.add(ConnectedAccount(service: .claude, configDirectory: nil)))
        #expect(store.add(ConnectedAccount(service: .claude, configDirectory: "/tmp/claude-work")))
        #expect(store.accounts.count == 2)
    }

    @Test func dashboardSortsByLowestLeft() {
        func usage(_ service: AccountService, used: Double?) -> AccountUsage {
            AccountUsage(
                account: ConnectedAccount(service: service),
                windows: used.map { [RateLimitWindow(id: "w", label: "5h", usedPercent: $0, windowMinutes: 300)] } ?? []
            )
        }
        let a = usage(.claude, used: 10), b = usage(.codex, used: 95), c = usage(.gemini, used: nil)
        let dashboard = UsageDashboard(accounts: [a, b, c])
        #expect(dashboard.accounts.map(\.id) == [b.id, a.id, c.id])
        #expect(dashboard.lowestPercentLeft == 5)
        #expect(dashboard.severity == .critical)
    }
}
