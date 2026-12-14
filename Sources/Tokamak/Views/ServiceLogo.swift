import AppKit
import SwiftUI
import TokamakCore

/// Bundled service logo in a rounded tile. OpenAI and Antigravity marks sit on a white tile in both modes.
struct ServiceLogo: View {
    let service: AccountService
    var size: CGFloat = 22

    private var fileName: String {
        switch service {
        case .claude: return "claude"
        case .codex: return "openai"
        case .gemini: return "antigravity"
        case .grok: return "grok"
        case .opencode: return "opencode"
        }
    }

    private var symbolName: String? {
        service == .opencode ? "chevron.left.forwardslash.chevron.right" : nil
    }

    private var onWhiteTile: Bool { service == .codex || service == .gemini }

    private var image: NSImage? {
        Bundle.module.url(forResource: fileName, withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    var body: some View {
        let radius = size * 0.3
        Group {
            if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: size * 0.5, weight: .semibold))
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: onWhiteTile ? .fit : .fill)
                    .padding(onWhiteTile ? size * 0.12 : 0)
            } else {
                Text(service.displayName.prefix(1))
                    .font(.system(size: size * 0.5, weight: .bold))
            }
        }
        .frame(width: size, height: size)
        .background(onWhiteTile ? Color.white : Color.clear)
        .clipShape(.rect(cornerRadius: radius))
        .overlay {
            if onWhiteTile {
                RoundedRectangle(cornerRadius: radius).strokeBorder(.separator)
            }
        }
        .accessibilityLabel(service.displayName)
    }
}
