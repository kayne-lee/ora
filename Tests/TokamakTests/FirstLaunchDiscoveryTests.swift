import Foundation
import Testing
@testable import TokamakCore

private struct StubProvider: AccountUsageProvider {
    let service: AccountService
    let login: DiscoveredLogin?
    func discover(configDirectory: String?) async -> DiscoveredLogin? { login }
    func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage { AccountUsage(account: account) }
}

@MainActor
@Suite("FirstLaunchDiscovery")
struct FirstLaunchDiscoveryTests {
    private func makeStore() -> AccountStore {
        let suite = "tokamak.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return AccountStore(userDefaults: defaults)
    }

    @Test func addsOneAccountPerLoggedInProviderOnce() async {
        let store = makeStore()
        let providers: [any AccountUsageProvider] = [
            StubProvider(service: .claude, login: DiscoveredLogin()),
            StubProvider(service: .codex, login: nil),
            StubProvider(service: .grok, login: DiscoveredLogin()),
        ]
        await runFirstLaunchDiscovery(store: store, providers: providers)
        #expect(store.accounts.map(\.service) == [.claude, .grok])
        #expect(store.hasRunFirstLaunchDiscovery)

        await runFirstLaunchDiscovery(
            store: store, providers: [StubProvider(service: .gemini, login: DiscoveredLogin())])
        #expect(store.accounts.count == 2)
    }
}
