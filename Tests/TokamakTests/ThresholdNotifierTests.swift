import Foundation
import Testing
@testable import TokamakCore

private actor AlertCollector {
    private(set) var alerts: [ThresholdAlert] = []
    func append(_ alert: ThresholdAlert) { alerts.append(alert) }
}

@Suite("ThresholdNotifier")
struct ThresholdNotifierTests {
    private func dashboard(_ account: ConnectedAccount, used: Double, email: String? = nil) -> UsageDashboard {
        UsageDashboard(accounts: [
            AccountUsage(
                account: account,
                email: email,
                windows: [RateLimitWindow(id: "5h", label: "5h", usedPercent: used, windowMinutes: 300)]
            )
        ])
    }

    @Test func firesOnceEscalatesAndResets() async {
        let collector = AlertCollector()
        let notifier = ThresholdNotifier { await collector.append($0) }
        let account = ConnectedAccount(service: .claude, label: "Work")

        #expect(await notifier.evaluate(dashboard(account, used: 72)).isEmpty)
        let warn = await notifier.evaluate(dashboard(account, used: 88))
        #expect(warn.count == 1)
        #expect(warn[0].severity == .warning)
        #expect(warn[0].title == "Claude · Work: 12% left")
        #expect(await notifier.evaluate(dashboard(account, used: 90)).isEmpty)
        let crit = await notifier.evaluate(dashboard(account, used: 96))
        #expect(crit.map(\.severity) == [.critical])
        #expect(await notifier.evaluate(dashboard(account, used: 85)).isEmpty)
        #expect(await notifier.evaluate(dashboard(account, used: 40)).isEmpty)
        #expect(await notifier.evaluate(dashboard(account, used: 81)).count == 1)
        #expect(await collector.alerts.count == 3)
    }

    @Test func nonOKPassKeepsAlertState() async {
        let notifier = ThresholdNotifier { _ in }
        let account = ConnectedAccount(service: .claude)
        #expect(await notifier.evaluate(dashboard(account, used: 88)).count == 1)
        let down = UsageDashboard(accounts: [AccountUsage(account: account, status: .unavailable("down"))])
        #expect(await notifier.evaluate(down).isEmpty)
        #expect(await notifier.evaluate(dashboard(account, used: 88)).isEmpty)
    }

    @Test func accountsTrackedIndependentlyAndDisabledIsSilent() async {
        let notifier = ThresholdNotifier { _ in }
        let a = ConnectedAccount(service: .claude)
        let b = ConnectedAccount(service: .codex)
        #expect(await notifier.evaluate(dashboard(a, used: 90), enabled: false).isEmpty)
        #expect(await notifier.evaluate(dashboard(a, used: 90)).count == 1)
        #expect(await notifier.evaluate(dashboard(b, used: 90)).count == 1)
    }

    @Test func titleFallsBackToEmailThenNothing() async {
        let notifier = ThresholdNotifier { _ in }
        let a = ConnectedAccount(service: .claude)
        let withEmail = await notifier.evaluate(dashboard(a, used: 90, email: "me@x.com"))
        #expect(withEmail[0].title == "Claude · me@x.com: 10% left")
        let b = ConnectedAccount(service: .grok)
        let bare = await notifier.evaluate(dashboard(b, used: 90))
        #expect(bare[0].title == "Grok: 10% left")
    }
}
