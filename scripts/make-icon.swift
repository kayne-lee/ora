// Draws the Ora icon: the website's flat ring on a frosted tile, light and dark, plus the menu bar ring.
// Usage: swift scripts/make-icon.swift <out-dir>
//   -> icon_1024.png and icon_dark_1024.png (app tiles), menubar.png / menubar@2x.png (black template ring)
// Then: copy art_light.png and art_dark.png to Packaging/AppIcon.icon/Assets/light.png and dark.png.
// build-app.sh compiles AppIcon.icon with actool; copy the AppIcon.icns it emits to Packaging/ as the fallback.
import AppKit

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

/// The website ring: radius 6.5 and stroke 2 on an 18-unit grid, `unit` points per grid unit.
func strokeRing(_ ctx: CGContext, center c: CGPoint, unit u: CGFloat, color ring: CGColor) {
    let r = 6.5 * u
    ctx.setLineWidth(2 * u)
    ctx.setStrokeColor(ring)
    ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
}

func render(size: Int, tile: Bool, dark: Bool = false, fullBleed: Bool = false, to url: URL) {
    let s = CGFloat(size)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    if tile {
        // macOS icon grid: 824pt rounded tile centered in 1024 with a soft drop shadow.
        let inset = fullBleed ? 0 : s * 100 / 1024, rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let corner = fullBleed ? 0 : rect.width * 0.225
        let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: color(0x000000, 0.3))
        ctx.addPath(path); ctx.setFillColor(color(dark ? 0x0d0f12 : 0xe2e7ee)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(path); ctx.clip()
        // The site's wallpaper: white to cool grey (dark: graphite to near black), with a faint blue glow top right.
        let stops = dark ? [color(0x2a2e35), color(0x0d0f12)] : [color(0xf8f9fb), color(0xe2e7ee)]
        let bg = CGGradient(colorsSpace: space, colors: stops as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
        let tint = dark ? color(0x3d5a80, 0.55) : color(0x9cc3ff, 0.35)
        let glow = CGGradient(colorsSpace: space, colors: [tint, tint.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
        let g = CGPoint(x: rect.maxX - rect.width * 0.2, y: rect.maxY - rect.height * 0.2)
        ctx.drawRadialGradient(glow, startCenter: g, startRadius: 0, endCenter: g, endRadius: rect.width * 0.6, options: [])
        strokeRing(ctx, center: CGPoint(x: rect.midX, y: rect.midY), unit: rect.width * 0.62 / 18, color: color(dark ? 0xf5f5f7 : 0x1b1b1f))
        ctx.restoreGState()
    } else {
        // Menu bar template: macOS recolors it, so only alpha matters.
        strokeRing(ctx, center: CGPoint(x: s / 2, y: s / 2), unit: s / 18, color: color(0x000000))
    }

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
render(size: 1024, tile: true, to: out.appendingPathComponent("icon_1024.png"))
render(size: 1024, tile: true, dark: true, to: out.appendingPathComponent("icon_dark_1024.png"))
// Square art for Packaging/AppIcon.icon (Icon Composer format), which carries the dark variant on macOS 26.
render(size: 1024, tile: true, fullBleed: true, to: out.appendingPathComponent("art_light.png"))
render(size: 1024, tile: true, dark: true, fullBleed: true, to: out.appendingPathComponent("art_dark.png"))
render(size: 18, tile: false, to: out.appendingPathComponent("menubar.png"))
render(size: 36, tile: false, to: out.appendingPathComponent("menubar@2x.png"))
