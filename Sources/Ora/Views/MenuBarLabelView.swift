import SwiftUI
import OraCore

struct MenuBarLabelView: View {
    let dashboard: UsageDashboard

    // Template ring: macOS draws it white/black to match the menu bar.
    private static let icon: NSImage = {
        let image = Bundle.module.image(forResource: "menubar") ?? NSImage(systemSymbolName: "circle.circle", accessibilityDescription: nil)!
        image.isTemplate = true
        return image
    }()

    // The menu bar draws template images in one color and ignores SwiftUI tints,
    // so warning and critical use a copy with the color baked in.
    private static func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: icon.size, flipped: false) { rect in
            icon.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }

    private static let warningIcon = tinted(.systemOrange)
    private static let criticalIcon = tinted(.systemRed)

    private var image: NSImage {
        switch dashboard.severity {
        case .normal: return Self.icon
        case .warning: return Self.warningIcon
        case .critical: return Self.criticalIcon
        }
    }

    var body: some View {
        let lowest = dashboard.lowestPercentLeft.map { Int($0) }
        Image(nsImage: image)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lowest.map { "Ora, lowest \($0) percent left" } ?? "Ora")
    }
}
