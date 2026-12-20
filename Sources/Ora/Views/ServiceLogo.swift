import AppKit
import SwiftUI
import OraCore

/// Bundled service logo in a rounded tile. In dark mode every mark sits on a dark tile, like the
/// providers' own dark Dock icons; Claude's star turns orange and the rest keep their colours or go white.
struct ServiceLogo: View {
    let service: AccountService
    var size: CGFloat = 22
    @Environment(\.colorScheme) private var colorScheme

    private var fileName: String {
        switch service {
        case .claude: return "claude"
        case .codex: return "openai"
        case .gemini: return "antigravity"
        case .grok: return "grok"
        case .opencode: return "opencode"
        }
    }

    private var onWhiteTile: Bool { service == .codex || service == .gemini }

    private func load(_ name: String) -> NSImage? {
        Bundle.module.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    private var image: NSImage? { load(fileName) }

    /// Dark-mode mark: a white mask tinted below, or (Antigravity, OpenCode) an image that keeps its colours.
    private var darkMark: (image: NSImage?, tint: Color?) {
        switch service {
        case .claude: return (load("claude-mark"), Color(red: 0.85, green: 0.47, blue: 0.34))
        case .codex: return (load("openai-mark"), .white)
        case .grok: return (load("grok-mark"), .white)
        case .gemini: return (load("antigravity-mark"), nil)
        case .opencode: return (image, nil)
        }
    }

    var body: some View {
        if colorScheme == .dark, let mark = darkMark.image {
            darkTile(mark, tint: darkMark.tint)
        } else {
            lightTile
        }
    }

    private var darkPadding: CGFloat {
        switch service {
        case .grok: return 0.14
        case .claude, .opencode: return 0.16
        case .codex, .gemini: return 0.2
        }
    }

    private func darkTile(_ mark: NSImage, tint: Color?) -> some View {
        let radius = size * 0.3
        let markView = Image(nsImage: mark).resizable().interpolation(.high)
        return Group {
            if let tint {
                markView.renderingMode(.template).foregroundStyle(tint)
            } else {
                markView
            }
        }
        .aspectRatio(contentMode: .fit)
        .padding(size * darkPadding)
        .frame(width: size, height: size)
        .background(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.1)], startPoint: .top, endPoint: .bottom))
        .clipShape(.rect(cornerRadius: radius))
        .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.12)) }
        .accessibilityLabel(service.displayName)
    }

    @ViewBuilder private var lightTile: some View {
        let radius = size * 0.3
        Group {
            if let image {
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
