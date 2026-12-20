import SwiftUI
import TokamakCore

/// One glass card per account: logo, name, plan, email, then a bar of % left per window.
struct AccountCard: View {
    let usage: AccountUsage
    var now: Date = Date()

    private var title: String {
        usage.account.service.displayName + (usage.account.label.map { " · \($0)" } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ServiceLogo(service: usage.account.service)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(title).font(.headline)
                        if let plan = usage.plan {
                            Text(plan)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    if let email = usage.email {
                        Text(email).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            switch usage.status {
            case .ok:
                if usage.windows.isEmpty {
                    Text("No limits reported").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(usage.windows) { WindowRow(window: $0, now: now) }
                }
            case .signInAgain(let hint):
                StatusLine(message: "Sign in again", hint: hint, color: .orange)
            case .unavailable(let message):
                StatusLine(message: message, hint: nil, color: .secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

private struct WindowRow: View {
    let window: RateLimitWindow
    let now: Date

    @State private var isHovering = false

    private var left: Double { 100 - window.usedPercent }

    private var tint: Color {
        switch window.severity {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    var body: some View {
        let reset = ResetFormatter.text(resetsAt: window.resetsAt, now: now, calendar: .current)
        let runOut = window.projectedRunOut(now: now).map { ResetFormatter.clockText(at: $0, now: now, calendar: .current) }
        let percentText = "\(Int(left))% left"
        let hasDetail = reset != nil || runOut != nil
        HStack(spacing: 8) {
            // Fixed label and value columns so every row's bar starts and ends at the same x.
            Text(window.label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 92, alignment: .leading)
                .help(window.label)
            // At rest: bar and % left. Hovering swaps both for the reset and forecast, using their whole width.
            ZStack(alignment: .leading) {
                HStack(spacing: 8) {
                    ProgressView(value: left, total: 100)
                        .tint(tint)
                    Text(percentText)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .frame(width: 60, alignment: .trailing)
                }
                .opacity(isHovering && hasDetail ? 0 : 1)
                if hasDetail {
                    let resetText = Text(reset.map { "Resets \($0)" } ?? "").foregroundStyle(.secondary)
                    let separator = Text(reset != nil && runOut != nil ? " · " : "").foregroundStyle(.secondary)
                    let runOutText = Text(runOut.map { "out ~\($0)" } ?? "")
                        .foregroundStyle(window.severity == .critical ? .red : .orange)
                    Text("\(resetText)\(separator)\(runOutText)")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .opacity(isHovering ? 1 : 0)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
        }
        .font(.caption)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [window.label, percentText, reset.map { "resets \($0)" }, runOut.map { "runs out around \($0)" }]
                .compactMap { $0 }.joined(separator: ", ")
        )
    }
}

private struct StatusLine: View {
    let message: String
    let hint: String?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.callout)
                .foregroundStyle(color)
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
