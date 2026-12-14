import AppKit
import SwiftUI
import TokamakCore

struct PopoverView: View {
    let store: UsageStore
    let onConnectAccount: () -> Void

    @Environment(\.openSettings) private var openSettings

    private var dashboard: UsageDashboard { store.dashboard }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            // shortcut: no scrolling; fine for the handful of accounts people connect, add a ScrollView if that grows.
            GlassEffectContainer(spacing: 8) {
                VStack(spacing: 8) {
                    if dashboard.accounts.isEmpty {
                        emptyCard
                    } else {
                        ForEach(dashboard.accounts) { AccountCard(usage: $0) }
                    }
                }
            }

            footer
        }
        .padding(12)
        .frame(width: 340)
    }

    private var header: some View {
        HStack {
            Text("Usage left").font(.headline)
            Spacer()
            if store.isRefreshing {
                ProgressView().controlSize(.mini)
            } else {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Refresh")
                .accessibilityLabel("Refresh")
            }
            if !dashboard.accounts.isEmpty {
                Text("Updated \(dashboard.updatedAt, format: .relative(presentation: .named))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Text("Connect your first account").font(.headline)
            Text("Tokamak reads the login your Claude, Codex, Antigravity, Grok or OpenCode CLI already saved.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Connect account", action: onConnectAccount)
                .buttonStyle(.glassProminent)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private var footer: some View {
        HStack {
            Button("+ Connect account", action: onConnectAccount)
            Spacer()
            Button {
                NSApp.activate()
                openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Settings")
            .accessibilityLabel("Settings")
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }
}
