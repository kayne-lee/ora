import SwiftUI
import TokamakCore

struct SettingsRootView: View {
    let settings: TokamakSettings
    let accounts: AccountStore
    let providers: [any AccountUsageProvider]
    /// Latest usage, for the status dots in Accounts; none shown when nil.
    var dashboard: UsageDashboard? = nil

    private enum Pane: String, CaseIterable, Identifiable {
        case accounts = "Accounts", general = "General", alerts = "Alerts"

        var id: Self { self }

        var symbol: String {
            switch self {
            case .accounts: return "at"
            case .general: return "gearshape"
            case .alerts: return "bell.badge"
            }
        }
    }

    @State private var pane: Pane? = .accounts

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { pane in
                Label(pane.rawValue, systemImage: pane.symbol)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            switch pane ?? .accounts {
            case .accounts:
                AccountsPane(accounts: accounts, providers: providers, dashboard: dashboard)
            case .general:
                GeneralPane(settings: settings)
            case .alerts:
                AlertsPane(settings: settings)
            }
        }
        .frame(minWidth: 600, minHeight: 420)
    }
}
