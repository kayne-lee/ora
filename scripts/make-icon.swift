// Draws the Tokamak icon: a glowing plasma torus wrapped in magnet coils.
// Usage: swift scripts/make-icon.swift <out-dir>  -> icon_1024.png (app tile) and menubar.png / menubar@2x.png (black template ring, same as the website)
import AppKit

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func render(size: Int, tile: Bool, to url: URL) {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    if tile {
        // macOS icon grid: 824pt squircle-ish tile centered in 1024 with a soft drop shadow.
        let inset = s * 100 / 1024, rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let path = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: color(0x000000, 0.45))
        ctx.addPath(path); ctx.setFillColor(color(0x140A2E)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(path); ctx.clip()
        let bg = CGGradient(colorsSpace: space, colors: [color(0x3B1C6E), color(0x120826)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
        let glow = CGGradient(colorsSpace: space, colors: [color(0xFF5FA2, 0.55), color(0xFF5FA2, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: s / 2, y: s / 2), startRadius: 0,
                               endCenter: CGPoint(x: s / 2, y: s / 2), endRadius: s * 0.42, options: [])
        // A few stars.
        for (x, y, r) in [(0.24, 0.78, 0.008), (0.77, 0.80, 0.006), (0.82, 0.26, 0.009), (0.20, 0.24, 0.005), (0.68, 0.70, 0.004)] {
            ctx.setFillColor(color(0xFFFFFF, 0.8))
            ctx.fillEllipse(in: CGRect(x: s * x - s * r, y: s * y - s * r, width: s * r * 2, height: s * r * 2))
        }
        ctx.restoreGState()
    }

    // Torus seen from slightly above: a thick ellipse. Scale up when there's no tile.
    let k: CGFloat = tile ? 1 : 1.45
    let c = CGPoint(x: s / 2, y: s / 2)
    let rx = s * 0.27 * k, ry = s * 0.15 * k, thick = s * (tile ? 0.085 : 0.17)
    let ring = CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2)

    func coils(front: Bool) {
        // Magnet coils: small upright ovals around the ring; draw the back half first, front half over the plasma.
        let n = 10
        for i in 0..<n {
            let a = CGFloat(i) / CGFloat(n) * 2 * .pi + 0.31
            let isFront = sin(a) < 0
            guard isFront == front else { continue }
            let p = CGPoint(x: c.x + rx * cos(a), y: c.y + ry * sin(a))
            let w = thick * 0.55 * (0.55 + 0.45 * abs(sin(a))), h = thick * 1.45
            ctx.setStrokeColor(front ? color(0xE8ECF8) : color(0x9AA3C7, 0.8))
            ctx.setLineWidth(s * (tile ? 0.016 : 0.07))
            ctx.strokeEllipse(in: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h))
        }
    }

    if !tile {
        // Menu bar template: the website's flat ring (r 6.5, stroke 2 on an 18 grid); macOS recolors it (only alpha matters).
        let r = s * 6.5 / 18
        ctx.setLineWidth(s * 2 / 18); ctx.setStrokeColor(color(0x000000))
        ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try! rep.representation(using: .png, properties: [:])!.write(to: url)
        return
    }
    coils(front: false)
    // Plasma: stroke the ellipse, then fill that stroke with a hot gradient and a glow.
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * (tile ? 0.06 : 0.04), color: color(0xFF7A3D, 0.9))
    ctx.setLineWidth(thick); ctx.setStrokeColor(color(0xFF4F8B)); ctx.strokeEllipse(in: ring)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: ring); ctx.setLineWidth(thick); ctx.replacePathWithStrokedPath(); ctx.clip()
    let plasma = CGGradient(colorsSpace: space, colors: [color(0xFFE66D), color(0xFF8A3D), color(0xFF3D8B), color(0xB14DFF)] as CFArray,
                            locations: [0, 0.35, 0.7, 1])!
    ctx.drawLinearGradient(plasma, start: CGPoint(x: c.x, y: c.y + ry + thick), end: CGPoint(x: c.x, y: c.y - ry - thick), options: [])
    // Hot inner core line.
    ctx.setStrokeColor(color(0xFFFFFF, 0.75)); ctx.setLineWidth(thick * 0.18); ctx.strokeEllipse(in: ring)
    ctx.restoreGState()
    coils(front: true)

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
render(size: 1024, tile: true, to: out.appendingPathComponent("icon_1024.png"))
render(size: 18, tile: false, to: out.appendingPathComponent("menubar.png"))
render(size: 36, tile: false, to: out.appendingPathComponent("menubar@2x.png"))
