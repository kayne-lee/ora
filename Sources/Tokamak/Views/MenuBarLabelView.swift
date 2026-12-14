import SwiftUI
import TokamakCore

struct MenuBarLabelView: View {
    let dashboard: UsageDashboard
    let showPercent: Bool

    private var tint: Color {
        switch dashboard.severity {
        case .normal: return .primary
        case .warning: return .orange
        case .critical: return .red
        }
    }

    var body: some View {
        let lowest = dashboard.lowestPercentLeft.map { Int($0) }
        HStack(spacing: 4) {
            Image(systemName: "circle.circle")
            if showPercent, let lowest {
                Text("\(lowest)%").monospacedDigit()
            }
        }
        .foregroundStyle(tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lowest.map { "Tokamak, lowest \($0) percent left" } ?? "Tokamak")
    }
}
