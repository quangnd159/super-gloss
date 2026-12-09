// Draws the DMG window's background: the app icon's paper, washed with its orange rule,
// and an arrow from the app to Applications.
//   swift scripts/dmg/background.swift <out.png> <scale>
// release.sh renders it at 1x and 2x and joins them into one TIFF for Finder.
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let scale = Double(args[2]) else {
    FileHandle.standardError.write("usage: background.swift <out.png> <scale>\n".data(using: .utf8)!)
    exit(64)
}

// Keep in step with dmg/settings.py: icon centres, in points. Finder from macOS 26 always shows
// the toolbar, leaving 400pt of content in the window; earlier systems hide it and show 440.
let size = CGSize(width: 660, height: 440)
let app = CGPoint(x: 170, y: 190), applications = CGPoint(x: 490, y: 190)

let width = Int(size.width * scale), height = Int(size.height * scale)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Top-left origin in points, like Finder's icon positions.
ctx.translateBy(x: 0, y: CGFloat(height))
ctx.scaleBy(x: scale, y: -scale)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

// Warm paper, then pools of light over it: the icon's cream and its rule's orange,
// spread through rose and gold so the cream icon stands clear of the page.
ctx.setFillColor(rgb(0xF6D9C8))
ctx.fill(CGRect(origin: .zero, size: size))

func glow(_ centre: CGPoint, _ radius: CGFloat, _ hex: UInt32, _ alpha: CGFloat) {
    let gradient = CGGradient(colorsSpace: space, colors: [rgb(hex, alpha), rgb(hex, alpha * 0.5), rgb(hex, 0)] as CFArray,
                              locations: [0, 0.5, 1])!
    ctx.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: radius, options: [])
}
glow(CGPoint(x: -20, y: 430), 420, 0xEE8E86, 0.8)    // rose, bottom left
glow(CGPoint(x: 700, y: -30), 420, 0xFBCB8C, 0.9)    // gold, top right
glow(CGPoint(x: 690, y: 430), 440, 0xE5602F, 0.9)    // the rule's orange, bottom right
glow(CGPoint(x: 330, y: 470), 260, 0xF07A5A, 0.55)   // coral, under the arrow
glow(CGPoint(x: 230, y: -60), 380, 0xFFF6EC, 0.95)   // daylight, from above

// The arrow: the margin rule turned on its side, in frosted glass.
let y = app.y, from = app.x + 92, to = applications.x - 92, head: CGFloat = 15
let arrow = CGMutablePath()
arrow.move(to: CGPoint(x: from, y: y)); arrow.addLine(to: CGPoint(x: to, y: y))
arrow.move(to: CGPoint(x: to - head, y: y - head)); arrow.addLine(to: CGPoint(x: to, y: y))
arrow.addLine(to: CGPoint(x: to - head, y: y + head))
// The shaft and the head's strokes overlap; stroking them into one mask merges them into a
// single shape (filling their outlines together would leave notches where they cross).
let maskContext = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
maskContext.scaleBy(x: scale, y: scale)  // unflipped: clip(to:mask:) flips it back
maskContext.addPath(arrow)
maskContext.setLineWidth(9); maskContext.setLineCap(.round); maskContext.setLineJoin(.round)
maskContext.setStrokeColor(gray: 1, alpha: 1); maskContext.strokePath()
let mask = maskContext.makeImage()!
let canvas = CGRect(origin: .zero, size: size)

// Shadow first, cast by the merged shape, then the glass itself with a faint warm underside.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 14, color: rgb(0xB8471F, 0.4))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.clip(to: canvas, mask: mask)
ctx.setFillColor(rgb(0xFFFFFF)); ctx.fill(canvas)
ctx.endTransparencyLayer()
ctx.restoreGState()

ctx.saveGState()
ctx.clip(to: canvas, mask: mask)
let sheen = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF), rgb(0xFFF1E8)] as CFArray, locations: [0.4, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: y - head), end: CGPoint(x: 0, y: y + head),
                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

// Grain: ±1 level of noise, so the wash never bands on any display.
let pixels = ctx.data!.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * height)
var seed: UInt64 = 0x5EED
for row in 0..<height {
    for column in 0..<width {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let noise = Int(seed >> 62) - 1   // -1, 0, 1, 2 → mostly ±1
        let i = row * ctx.bytesPerRow + column * 4
        for c in 0..<3 { pixels[i + c] = UInt8(clamping: Int(pixels[i + c]) + noise) }
    }
}

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
rep.size = size  // 72 dpi at 1x, 144 at 2x
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
