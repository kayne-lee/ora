import SwiftUI
import TokamakCore

struct MenuBarLabelView: View {
    let snapshot: UsageSnapshot
    let showPercent: Bool

    private var severity: LimitSeverity {
        snapshot.overallSeverity
    }

    private var highestPercent: Double? {
        snapshot.highestLimitPercent
    }

    var body: some View {
        HStack(spacing: 4) {
            iconView
            if showPercent, let percent = highestPercent {
                Text("\(Int(percent.rounded()))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(tintColor)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var iconView: some View {
        switch severity {
        case .normal:
            Image(systemName: "circle.circle")
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
        case .warning, .critical:
            Image(systemName: "circle.circle")
                .symbolRenderingMode(.palette)
                .foregroundStyle(tintColor)
        }
    }

    private var tintColor: Color {
        switch severity {
        case .normal:
            return .primary
        case .warning:
            return .orange
        case .critical:
            return .red
        }
    }

    private var accessibilityText: String {
        guard let highestPercent else {
            return "Tokamak, no active rate limits"
        }
        let rounded = Int(highestPercent.rounded())
        switch severity {
        case .normal:
            return "Tokamak, highest rate limit \(rounded) percent"
        case .warning:
            return "Tokamak, warning, highest rate limit \(rounded) percent"
        case .critical:
            return "Tokamak, critical, highest rate limit \(rounded) percent"
        }
    }
}
