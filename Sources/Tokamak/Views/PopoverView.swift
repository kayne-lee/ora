import AppKit
import SwiftUI
import TokamakCore

struct PopoverView: View {
    let store: UsageStore
    var onOpenSettings: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettingsAction

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar

            Divider()

            contentBody

            Divider()

            footerBar
        }
        .padding(16)
        .frame(width: 340)
        .onExitCommand {
            dismiss()
        }
        .background {
            Button("") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .hidden()
            .accessibilityHidden(true)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("Tokamak")
                .font(.headline)

            Spacer()

            Picker(
                "Range",
                selection: Binding(
                    get: { store.selectedRange },
                    set: { store.selectRange($0) }
                )
            ) {
                ForEach(UsageRange.allCases) { range in
                    Text(range.displayName).tag(range)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 82)
            .accessibilityLabel("Usage time range")

            Button {
                Task { await store.refresh() }
            } label: {
                Group {
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .keyboardShortcut("r", modifiers: .command)
            .help("Refresh usage (⌘R)")
            .accessibilityLabel("Refresh usage")

            Button {
                openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(",", modifiers: .command)
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
        }
    }

    // MARK: - Body

    @ViewBuilder
    private var contentBody: some View {
        let visibleAgents = store.snapshot.visibleAgents

        if visibleAgents.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)

                Text("No AI coding agents found")
                    .font(.subheadline.weight(.medium))

                Text("Install Claude Code or Codex CLI and start a session to see live token usage here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .padding(.horizontal, 8)
            .accessibilityElement(children: .combine)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                ViewThatFits(in: .vertical) {
                    agentCardList(agents: visibleAgents, now: context.date)

                    ScrollView {
                        agentCardList(agents: visibleAgents, now: context.date)
                    }
                    .frame(maxHeight: 420)
                }
            }
        }
    }

    private func agentCardList(agents: [AgentUsage], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(agents) { agent in
                AgentCard(
                    agent: agent,
                    range: store.snapshot.range,
                    now: now
                )
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            let sevenDays = store.snapshot.combinedDailyTotals(days: 7, now: context.date)
            let sevenDayTotal = sevenDays.reduce(0) { $0.saturatingAdd($1.tokens.totalTokens) }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    SparklineView(dailyTotals: sevenDays, width: 56, height: 16)

                    Text(sevenDayTotal > 0 ? "7d: \(TokenFormatter.compact(sevenDayTotal))" : "Last 7 days")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.quaternary)

                    Text(relativeUpdatedText(from: store.snapshot.updatedAt, to: context.date))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)

                Spacer()

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
                .keyboardShortcut("q", modifiers: .command)
                .help("Quit Tokamak (⌘Q)")
            }
        }
    }

    // MARK: - Actions & Formatting

    private func openSettings() {
        if let onOpenSettings {
            onOpenSettings()
            return
        }
        NSApp.activate()
        openSettingsAction()
    }

    private func relativeUpdatedText(from updatedAt: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(updatedAt)))
        if seconds < 5 {
            return "Updated just now"
        } else if seconds < 60 {
            return "Updated \(seconds)s ago"
        } else if seconds < 3600 {
            return "Updated \(seconds / 60)m ago"
        } else {
            return "Updated \(seconds / 3600)h ago"
        }
    }
}
