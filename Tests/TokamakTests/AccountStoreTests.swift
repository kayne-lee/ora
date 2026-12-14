import Foundation
import Testing
@testable import TokamakCore

@MainActor
@Suite("AccountStore")
struct AccountStoreTests {
    @Test func addsAndPersists() {
        let test = TestDefaults()
        defer { test.remove() }
        let defaults = test.defaults
        let store = AccountStore(userDefaults: defaults)
        #expect(store.add(ConnectedAccount(service: .claude)))
        #expect(AccountStore(userDefaults: defaults).accounts.count == 1)
    }

    @Test func refusesDuplicateLogin() {
        let test = TestDefaults()
        defer { test.remove() }
        let store = AccountStore(userDefaults: test.defaults)
        #expect(store.add(ConnectedAccount(service: .claude, configDirectory: nil)))
        #expect(!store.add(ConnectedAccount(service: .claude, configDirectory: "~/.claude")))
    }

    @Test func allowsSecondFolder() {
        let test = TestDefaults()
        defer { test.remove() }
        let store = AccountStore(userDefaults: test.defaults)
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
