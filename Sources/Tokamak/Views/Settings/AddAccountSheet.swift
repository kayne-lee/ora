import AppKit
import SwiftUI
import TokamakCore

struct AddAccountSheet: View {
    let accounts: AccountStore
    let providers: [any AccountUsageProvider]

    @Environment(\.dismiss) private var dismiss
    @State private var service: AccountService = .claude
    /// nil = the service's default folder.
    @State private var folder: String?
    @State private var result: Discovery = .searching
    @State private var isDuplicate = false

    private enum Discovery: Equatable {
        case searching, found(DiscoveredLogin), notFound
    }

    private struct DiscoveryKey: Hashable {
        let service: AccountService
        let folder: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Account").font(.headline)

            VStack(spacing: 2) {
                ForEach(AccountService.allCases) { option in
                    serviceRow(option)
                }
            }

            resultBox

            if isDuplicate {
                Text("This account is already connected.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isFound)
            }
        }
        .padding(16)
        .frame(width: 380)
        .task(id: DiscoveryKey(service: service, folder: folder)) {
            result = .searching
            isDuplicate = false
            let provider = providers.first { $0.service == service }
            let login = await provider?.discover(configDirectory: folder)
            guard !Task.isCancelled else { return }
            result = login.map(Discovery.found) ?? .notFound
        }
    }

    private var isFound: Bool {
        if case .found = result { return true }
        return false
    }

    private func serviceRow(_ option: AccountService) -> some View {
        Button {
            guard option != service else { return }
            service = option
            folder = nil
        } label: {
            HStack(spacing: 10) {
                ServiceLogo(service: option, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.displayName).fontWeight(.semibold)
                    Text(Self.subtitle(option)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if option == service {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .padding(8)
            .contentShape(.rect)
            .background(option == service ? AnyShapeStyle(.selection.opacity(0.25)) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(option == service ? .isSelected : [])
    }

    private var resultBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch result {
            case .searching:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking for a \(service.displayName) login…").foregroundStyle(.secondary)
                }
            case .found(let login):
                Text(Self.foundText(service, login))
            case .notFound:
                Text("No \(service.displayName) login found. Run \(service.cliName) and sign in, then try again.")
            }

            HStack(spacing: 4) {
                if let shown = shownFolder {
                    Text("From \(shown)")
                }
                if service.supportsCustomFolder {
                    Text(shownFolder == nil ? "Different account?" : "· Different account?")
                    Button("Choose another config folder…", action: chooseFolder)
                        .buttonStyle(.link)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 10))
    }

    private var shownFolder: String? {
        (folder ?? service.defaultConfigDirectory?.path).map { ($0 as NSString).abbreviatingWithTildeInPath }
    }

    private static func foundText(_ service: AccountService, _ login: DiscoveredLogin) -> String {
        "Found \(service.displayName) login"
            + (login.email.map { ": \($0)" } ?? "")
            + (login.plan.map { " (\($0))" } ?? "")
    }

    private static func subtitle(_ service: AccountService) -> String {
        switch service {
        case .claude: return "Pro / Max via Claude Code"
        case .codex: return "ChatGPT plan via Codex CLI"
        case .gemini: return "Google account via Antigravity CLI (agy)"
        case .grok: return "xAI account via Grok CLI"
        case .opencode: return "Rate limits via OpenCode CLI"
        }
    }

    private func connect() {
        if accounts.add(ConnectedAccount(service: service, configDirectory: folder)) {
            dismiss()
        } else {
            isDuplicate = true
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = "Choose the \(service.displayName) CLI config folder"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        if panel.runModal() == .OK, let url = panel.url {
            folder = url.path
        }
    }
}
