import SwiftUI
import TokamakCore

struct MenuBarLabelView: View {
    let dashboard: UsageDashboard
    let showPercent: Bool

    // Template ring: macOS draws it white/black to match the menu bar, and the severity tint colors it.
    private static let icon: NSImage = {
        let image = Bundle.module.image(forResource: "menubar") ?? NSImage(systemSymbolName: "circle.circle", accessibilityDescription: nil)!
        image.isTemplate = true
        return image
    }()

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
            Image(nsImage: Self.icon)
            if showPercent, let lowest {
                Text("\(lowest)%").monospacedDigit()
            }
        }
        .foregroundStyle(tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lowest.map { "Tokamak, lowest \($0) percent left" } ?? "Tokamak")
    }
}
