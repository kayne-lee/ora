import Foundation
import Testing
@testable import TokamakCore

private actor Probe {
    var calls: [UUID: Int] = [:]
    var running = 0
    var peak = 0

    func enter(_ id: UUID) {
        calls[id, default: 0] += 1
        running += 1
        peak = max(peak, running)
    }
    func leave() { running -= 1 }
    func count(_ id: UUID) -> Int { calls[id, default: 0] }
}

private struct FakeProvider: AccountUsageProvider {
    let service: AccountService
    let probe: Probe
    var status: AccountStatus = .ok
    var delay: Duration = .zero

    func discover(configDirectory: String?) async -> DiscoveredLogin? { nil }

    func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        await probe.enter(account.id)
        try? await Task.sleep(for: delay)
        await probe.leave()
        return AccountUsage(account: account, status: status, fetchedAt: now)
    }
}

@MainActor
@Suite("UsageStore")
struct UsageStoreTests {
    @Test func fetchesAllAccountsInParallel() async {
        let probe = Probe()
        let services: [AccountService] = [.claude, .codex, .gemini]
        let accounts = services.map { ConnectedAccount(service: $0) }
        let store = UsageStore(
            providers: services.map { FakeProvider(service: $0, probe: probe, delay: .milliseconds(100)) },
            accounts: accounts,
            cache: nil
        )
        await store.refresh()
        #expect(store.dashboard.accounts.count == 3)
        #expect(await probe.peak >= 2)
    }

    @Test func oneSlowFailingProviderDoesNotBlockOthers() async {
        let probe = Probe()
        let accounts = [AccountService.claude, .codex, .gemini].map { ConnectedAccount(service: $0) }
        let store = UsageStore(
            providers: [
                FakeProvider(service: .claude, probe: probe),
                FakeProvider(service: .codex, probe: probe, status: .unavailable("boom"), delay: .milliseconds(200)),
                FakeProvider(service: .gemini, probe: probe)
            ],
            accounts: accounts,
            cache: nil
        )
        await store.refresh()
        #expect(store.dashboard.accounts.count == 3)
        let failing = store.dashboard.accounts.first { $0.account.service == .codex }
        #expect(failing?.status == .unavailable("boom"))
    }

    @Test func skipsRateLimitedAccountFor300s() async {
        let probe = Probe()
        let account = ConnectedAccount(service: .claude)
        let store = UsageStore(
            providers: [FakeProvider(service: .claude, probe: probe, status: .rateLimited)],
            accounts: [account],
            cache: nil
        )
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        await store.refresh(now: t0)
        await store.refresh(now: t0.addingTimeInterval(60))
        #expect(await probe.count(account.id) == 1)
        #expect(store.dashboard.accounts.first?.status.isRateLimited == true)
        await store.refresh(now: t0.addingTimeInterval(301))
        #expect(await probe.count(account.id) == 2)
    }

    @Test func accountWithNoProviderIsUnavailable() async {
        let store = UsageStore(providers: [], accounts: [ConnectedAccount(service: .grok)], cache: nil)
        await store.refresh()
        guard case .unavailable = store.dashboard.accounts.first?.status else {
            Issue.record("expected unavailable")
            return
        }
    }
}
