// Draws the mounted disk's icon: an external drive whose face is the app icon's artwork
// (its paper, rule and g, from AppIcon.icon), on a silver base with a status light.
//   swift scripts/dmg/volume-icon.swift <AppIcon.icon> <out.iconset>
// release.sh turns the iconset into an .icns with iconutil.
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: volume-icon.swift <AppIcon.icon> <out.iconset>\n".data(using: .utf8)!)
    exit(64)
}
let assets = URL(fileURLWithPath: args[1]).appendingPathComponent("Assets")
let glyphs = ["rule.svg", "g.svg"].map { name -> NSImage in
    guard let image = NSImage(contentsOf: assets.appendingPathComponent(name)) else {
        FileHandle.standardError.write("can't read \(name)\n".data(using: .utf8)!)
        exit(66)
    }
    return image
}
let out = URL(fileURLWithPath: args[2])
try? FileManager.default.removeItem(at: out)
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

// Drawn on a 1024 grid, y up. A drive stands taller than it is wide, on a deep base, so it
// can't be taken for the app icon's squircle.
let face = NSRect(x: 182, y: 268, width: 660, height: 620)
let base = NSRect(x: 182, y: 136, width: 660, height: 132)
let radius: CGFloat = 44

func draw(in ctx: CGContext) {
    let body = NSBezierPath(roundedRect: NSRect(x: face.minX, y: base.minY, width: face.width, height: face.maxY - base.minY),
                            xRadius: radius, yRadius: radius)

    // One shadow for the whole drive, under the desk.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = rgb(0x000000, 0.32); shadow.shadowBlurRadius = 36; shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.set()
    rgb(0xD9D9DC).setFill(); body.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    body.addClip()

    // Face: the icon's paper, lighter at the top as Icon Composer's automatic gradient draws it.
    NSGradient(starting: rgb(0xFFFDF9), ending: rgb(0xF1ECE2))!.draw(in: face, angle: -90)
    // The icon's artwork (a 1024 grid) at a smaller scale, centred on the face.
    let side: CGFloat = 580
    let art = NSRect(x: face.midX - side / 2, y: face.midY - side / 2 + 4, width: side, height: side)
    for glyph in glyphs { glyph.draw(in: art, from: .zero, operation: .sourceOver, fraction: 1) }

    // Base: brushed aluminium with a dark seam under the face, a lit top edge, a shaded
    // underside, and a status light at the right.
    NSGradient(colors: [rgb(0xF7F7F9), rgb(0xE2E2E6), rgb(0xC4C4CA), rgb(0xA7A7AE)],
               atLocations: [0, 0.35, 0.8, 1], colorSpace: .sRGB)!.draw(in: base, angle: -90)
    rgb(0x000000, 0.28).setFill(); NSRect(x: base.minX, y: base.maxY - 4, width: base.width, height: 4).fill()
    rgb(0xFFFFFF, 0.9).setFill(); NSRect(x: base.minX, y: base.maxY - 8, width: base.width, height: 4).fill()
    let light = NSRect(x: base.maxX - 104, y: base.midY - 14, width: 48, height: 22)
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow(); glow.shadowColor = rgb(0xFFFFFF); glow.shadowBlurRadius = 14; glow.set()
    rgb(0xFFFFFF).setFill(); NSBezierPath(roundedRect: light, xRadius: 11, yRadius: 11).fill()
    NSGraphicsContext.restoreGraphicsState()
    rgb(0x000000, 0.12).setStroke()
    let socket = NSBezierPath(roundedRect: light.insetBy(dx: -3, dy: -3), xRadius: 14, yRadius: 14)
    socket.lineWidth = 2; socket.stroke()
    NSGraphicsContext.restoreGraphicsState()

    // A hairline round the body so the drive holds its edge on a light desktop.
    rgb(0x000000, 0.14).setStroke()
    let edge = NSBezierPath(roundedRect: body.bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: radius - 1.5, yRadius: radius - 1.5)
    edge.lineWidth = 3; edge.stroke()
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        // Left at 72 dpi: iconutil reads the @2x files' size from their names, and a 144 dpi
        // file makes Finder draw that size twice over, cropped.
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        context.imageInterpolation = .high
        draw(in: context.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
    }
}
