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

    private var left: Double { 100 - window.usedPercent }

    private var tint: Color {
        switch window.severity {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    var body: some View {
        let runOut = window.projectedRunOut(now: now)
        let reset = ResetFormatter.text(resetsAt: window.resetsAt, now: now, calendar: .current)
        HStack(spacing: 8) {
            Text(window.label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 52, maxWidth: 100, alignment: .leading)
                .help(window.label)
            ProgressView(value: left, total: 100)
                .tint(tint)
            // On track to run out before the reset: show when, in the row's tint, instead of the reset.
            let resetText = runOut.map {
                Text(" · out ~\(ResetFormatter.clockText(at: $0, now: now, calendar: .current))").foregroundStyle(tint)
            } ?? Text(reset.map { " · \($0)" } ?? "").foregroundStyle(.secondary)
            Text("\(Text("\(Int(left))% left").fontWeight(.semibold))\(resetText)")
                .monospacedDigit()
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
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
