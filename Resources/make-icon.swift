// Draws the app icon into an .iconset folder: swift make-icon.swift <out.iconset>
// Family style (Golos / Shepit / Rozmova): graphite base, soft glow in the app colour,
// mark with a light -> deep gradient. Kadr: four viewfinder corners and a rounded frame in the middle.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255, a])!
}
func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
}

/// Draws the 200x200 design (y down) scaled to `px`.
func render(_ px: Int) -> Data? {
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let k = CGFloat(px) / 200
    ctx.translateBy(x: 0, y: CGFloat(px))
    ctx.scaleBy(x: k, y: -k)

    let body = CGRect(x: 8, y: 8, width: 184, height: 184)
    let base = CGPath(roundedRect: body, cornerWidth: 44, cornerHeight: 44, transform: nil)

    ctx.saveGState()
    ctx.addPath(base); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x262a30), rgb(0x0c0d0f)]), start: CGPoint(x: 0, y: 8), end: CGPoint(x: 0, y: 192), options: [])
    // Soft glow in the app colour near the top.
    ctx.drawRadialGradient(gradient([rgb(0x4db8ff, 0.34), rgb(0x4db8ff, 0)]),
                           startCenter: CGPoint(x: 100, y: 8 + 184 * 0.42), startRadius: 0,
                           endCenter: CGPoint(x: 100, y: 8 + 184 * 0.42), endRadius: 184 * 0.6, options: [])
    ctx.restoreGState()

    // Thin white rim.
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 0.75, dy: 0.75), cornerWidth: 43.25, cornerHeight: 43.25, transform: nil))
    ctx.setStrokeColor(rgb(0xffffff, 0.09)); ctx.setLineWidth(1.5); ctx.strokePath()

    let mark = gradient([rgb(0xbfe6ff), rgb(0x1a8be0)])
    func fillGradient(in box: CGRect) {
        ctx.drawLinearGradient(mark, start: CGPoint(x: box.minX, y: box.minY), end: CGPoint(x: box.maxX, y: box.maxY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    // Corners: (start, corner, end)
    let corners: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: 52, y: 82), CGPoint(x: 52, y: 52), CGPoint(x: 82, y: 52)),
        (CGPoint(x: 148, y: 82), CGPoint(x: 148, y: 52), CGPoint(x: 118, y: 52)),
        (CGPoint(x: 52, y: 118), CGPoint(x: 52, y: 148), CGPoint(x: 82, y: 148)),
        (CGPoint(x: 148, y: 118), CGPoint(x: 148, y: 148), CGPoint(x: 118, y: 148)),
    ]
    for (a, c, b) in corners {
        let p = CGMutablePath()
        p.move(to: a)
        p.addArc(tangent1End: c, tangent2End: b, radius: 10)
        p.addLine(to: b)
        let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        ctx.saveGState()
        ctx.addPath(p.copy(strokingWithWidth: 13, lineCap: .round, lineJoin: .round, miterLimit: 10))
        ctx.clip()
        fillGradient(in: box)
        ctx.restoreGState()
    }
    // The frame in the middle.
    let sq = CGRect(x: 80, y: 80, width: 40, height: 40)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: sq, cornerWidth: 12, cornerHeight: 12, transform: nil)); ctx.clip()
    fillGradient(in: sq)
    ctx.restoreGState()

    guard let img = ctx.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
}

for base in [16, 32, 128, 256, 512] {
    for mult in [1, 2] {
        let name = mult == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try? render(base * mult)?.write(to: out.appendingPathComponent(name))
    }
}
