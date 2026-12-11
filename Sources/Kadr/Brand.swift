import AppKit
import SwiftUI

/// Kadr's own palette (sky blue): key / light / deep / ink (text on a blue button).
/// Red stays reserved for the recording signal.
enum Brand {
    static let keyNS = NSColor(srgbRed: 0x4d / 255, green: 0xb8 / 255, blue: 0xff / 255, alpha: 1)      // #4db8ff
    static let lightNS = NSColor(srgbRed: 0xbf / 255, green: 0xe6 / 255, blue: 0xff / 255, alpha: 1)    // #bfe6ff
    static let deepNS = NSColor(srgbRed: 0x1a / 255, green: 0x8b / 255, blue: 0xe0 / 255, alpha: 1)     // #1a8be0
    static let inkNS = NSColor(srgbRed: 0x04 / 255, green: 0x23 / 255, blue: 0x3a / 255, alpha: 1)      // #04233a
    /// Menu-bar glyph on a light menu bar: deeper so it keeps contrast.
    static let menuLightNS = NSColor(srgbRed: 0x0f / 255, green: 0x74 / 255, blue: 0xc4 / 255, alpha: 1) // #0f74c4
    static let recordNS = NSColor(srgbRed: 1, green: 0x5a / 255, blue: 0x52 / 255, alpha: 1)             // #ff5a52

    static let key = Color(nsColor: keyNS)
    static let light = Color(nsColor: lightNS)
    static let deep = Color(nsColor: deepNS)
    static let ink = Color(nsColor: inkNS)
    static let record = Color(nsColor: recordNS)
}

/// Primary button: blue fill, dark-blue label (replaces the system blue `.borderedProminent`).
struct BrandProminentStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Brand.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.key.opacity(configuration.isPressed ? 0.78 : 1)))
            .opacity(enabled ? 1 : 0.45)
    }
}

extension ButtonStyle where Self == BrandProminentStyle {
    static var brandProminent: BrandProminentStyle { BrandProminentStyle() }
}

/// The menu-bar glyph: viewfinder corners with a rounded frame in the middle (not a template image, so it
/// keeps its blue). While recording a dot sits beside it; the timer is the button title.
enum StatusGlyph {
    static func image(dot: NSColor? = nil) -> NSImage {
        let glyph: CGFloat = 18
        let size = NSSize(width: dot == nil ? glyph : glyph + 9, height: glyph)
        let img = NSImage(size: size, flipped: true) { _ in
            // A light menu bar needs the deeper blue to keep its contrast.
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            (dark ? Brand.keyNS : Brand.menuLightNS).set()
            let corners = NSBezierPath()
            corners.lineWidth = 1.7
            corners.lineCapStyle = .round
            corners.lineJoinStyle = .round
            func corner(_ a: NSPoint, _ c: NSPoint, _ b: NSPoint) {
                corners.move(to: a)
                corners.appendArc(from: c, to: b, radius: 1.7)
                corners.line(to: b)
            }
            corner(NSPoint(x: 2.5, y: 6.2), NSPoint(x: 2.5, y: 2.5), NSPoint(x: 6.2, y: 2.5))
            corner(NSPoint(x: 15.5, y: 6.2), NSPoint(x: 15.5, y: 2.5), NSPoint(x: 11.8, y: 2.5))
            corner(NSPoint(x: 2.5, y: 11.8), NSPoint(x: 2.5, y: 15.5), NSPoint(x: 6.2, y: 15.5))
            corner(NSPoint(x: 15.5, y: 11.8), NSPoint(x: 15.5, y: 15.5), NSPoint(x: 11.8, y: 15.5))
            corners.stroke()
            NSBezierPath(roundedRect: NSRect(x: 6.6, y: 6.6, width: 4.8, height: 4.8), xRadius: 1.5, yRadius: 1.5).fill()
            if let dot {
                dot.setFill()
                NSBezierPath(ovalIn: NSRect(x: glyph + 2, y: 5.5, width: 7, height: 7)).fill()
            }
            return true
        }
        img.isTemplate = false
        return img
    }
}
