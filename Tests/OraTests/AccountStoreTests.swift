import Foundation
import Testing
@testable import OraCore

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

    @Test func dashboardSortsByMostLeft() {
        func usage(_ service: AccountService, used: Double?) -> AccountUsage {
            AccountUsage(
                account: ConnectedAccount(service: service),
                windows: used.map { [RateLimitWindow(id: "w", label: "5h", usedPercent: $0, windowMinutes: 300)] } ?? []
            )
        }
        let a = usage(.claude, used: 10), b = usage(.codex, used: 95), c = usage(.gemini, used: nil)
        let dashboard = UsageDashboard(accounts: [a, b, c])
        #expect(dashboard.accounts.map(\.id) == [a.id, b.id, c.id])
        #expect(dashboard.lowestPercentLeft == 5)
        #expect(dashboard.severity == .critical)
    }

    @Test func ringUsesBestAccountPerService() {
        func usage(_ service: AccountService, used: Double) -> AccountUsage {
            AccountUsage(
                account: ConnectedAccount(service: service),
                windows: [RateLimitWindow(id: "w", label: "5h", usedPercent: used, windowMinutes: 300)]
            )
        }
        // Two drained Claude logins don't matter while a third is fresh.
        let rotating = UsageDashboard(accounts: [usage(.claude, used: 99), usage(.claude, used: 96), usage(.claude, used: 30)])
        #expect(rotating.lowestPercentLeft == 70)
        #expect(rotating.severity == .normal)

        // Every Claude login is low: Codex being fresh doesn't hide it.
        let drained = UsageDashboard(accounts: [usage(.claude, used: 99), usage(.claude, used: 85), usage(.codex, used: 10)])
        #expect(drained.lowestPercentLeft == 15)
        #expect(drained.severity == .warning)
    }
}
