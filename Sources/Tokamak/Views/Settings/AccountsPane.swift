import SwiftUI
import TokamakCore

struct AccountsPane: View {
    let accounts: AccountStore
    let providers: [any AccountUsageProvider]
    let dashboard: UsageDashboard?

    @State private var selection: UUID?
    @State private var renamingID: UUID?
    @State private var renameText = ""
    @State private var isAdding = false
    @FocusState private var focusedRenameID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List(selection: $selection) {
                ForEach(accounts.accounts) { account in
                    row(account)
                }
            }
            .listStyle(.inset)
            .clipShape(.rect(cornerRadius: 12))
            .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { ids in
                // Double-click starts renaming; commit whatever was being edited first.
                if let current = renamingID { commitRename(current) }
                guard let id = ids.first, let account = accounts.accounts.first(where: { $0.id == id }) else { return }
                renameText = account.label ?? ""
                renamingID = id
                Task { @MainActor in focusedRenameID = id }
            }

            HStack {
                Button("+ Add Account…") { isAdding = true }
                Button("Remove") {
                    if let selection { accounts.remove(id: selection) }
                    selection = nil
                }
                .disabled(selection == nil)
            }

            Text("Usage is fetched from each service with the login its CLI already saved. Nothing is sent anywhere else.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .navigationTitle("Accounts")
        .sheet(isPresented: $isAdding) {
            AddAccountSheet(accounts: accounts, providers: providers)
        }
    }

    @ViewBuilder
    private func row(_ account: ConnectedAccount) -> some View {
        let usage = dashboard?.accounts.first { $0.id == account.id }
        HStack(spacing: 10) {
            ServiceLogo(service: account.service, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                if renamingID == account.id {
                    TextField("Label", text: $renameText)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedRenameID, equals: account.id)
                        .onSubmit { commitRename(account.id) }
                        .onExitCommand {
                            renameText = account.label ?? ""
                            renamingID = nil
                        }
                        .onChange(of: focusedRenameID) { old, _ in
                            if old == account.id, renamingID == account.id { commitRename(account.id) }
                        }
                } else {
                    Text(title(account, usage)).fontWeight(.semibold)
                }
                let details = [usage?.email, usage?.plan, customFolder(account)].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let usage {
                StatusDot(status: usage.status)
            }
        }
        .padding(.vertical, 4)
        .tag(account.id)
    }

    private func commitRename(_ id: UUID) {
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts.rename(id: id, label: trimmed.isEmpty ? nil : trimmed)
        renamingID = nil
    }

    private func title(_ account: ConnectedAccount, _ usage: AccountUsage?) -> String {
        let name = account.service.displayName
        return (account.label ?? usage?.email).map { "\(name) · \($0)" } ?? name
    }

    /// The config folder, shown only when it isn't the service's default.
    private func customFolder(_ account: ConnectedAccount) -> String? {
        guard let path = account.configDirectory else { return nil }
        let expanded = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        guard expanded != account.service.defaultConfigDirectory?.standardizedFileURL.path else { return nil }
        return (expanded as NSString).abbreviatingWithTildeInPath
    }
}

private struct StatusDot: View {
    let status: AccountStatus

    var body: some View {
        let (text, color): (String, Color) = switch status {
        case .ok: ("Connected", .green)
        case .signInAgain: ("Sign in again", .orange)
        case .unavailable: ("Unavailable", .secondary)
        }
        Label {
            Text(text)
        } icon: {
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .font(.caption)
        .foregroundStyle(color)
        .help(Self.detail(status) ?? text)
    }

    private static func detail(_ status: AccountStatus) -> String? {
        switch status {
        case .ok: return nil
        case .signInAgain(let hint): return hint
        case .unavailable(let message): return message
        }
    }
}
