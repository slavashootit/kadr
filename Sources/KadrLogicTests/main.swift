import CoreGraphics
import Foundation
import KadrLogic

// Tiny test runner: `swift run KadrLogicTests`. Exit code 1 on any failure.
var failures = 0
func check(_ ok: Bool, _ what: String, file: StaticString = #file, line: UInt = #line) {
    if ok { print("✓ \(what)") } else { failures += 1; print("✗ \(what)  (\(file):\(line))") }
}

let dir = URL(fileURLWithPath: "/tmp/kadr", isDirectory: true)
func u(_ name: String) -> URL { dir.appendingPathComponent(name) }
let none: (URL) -> Bool = { _ in false }

// EditedName
check(EditedName.url(for: u("Kadr 1.png"), exists: none).lastPathComponent == "Kadr 1 (ред.).png", "edit goes next to the original")
check(EditedName.url(for: u("Kadr 1.jpg"), exists: none).lastPathComponent == "Kadr 1 (ред.).jpg", "JPEG stays JPEG")
check(EditedName.url(for: u("Photo.HEIC"), exists: none).lastPathComponent == "Photo (ред.).png", "HEIC is saved as PNG with .png")
check(EditedName.url(for: u("Kadr 1 (ред.).png"), exists: { _ in true }).lastPathComponent == "Kadr 1 (ред.).png", "saving an edit again updates it")
check(EditedName.url(for: u("Kadr 1 (ред. 3).png"), exists: { _ in true }).lastPathComponent == "Kadr 1 (ред. 3).png", "numbered edit updates in place")
let taken: Set<String> = ["Kadr 1 (ред.).png", "Kadr 1 (ред. 2).png"]
check(EditedName.url(for: u("Kadr 1.png"), exists: { taken.contains($0.lastPathComponent) }).lastPathComponent == "Kadr 1 (ред. 3).png",
      "a new edit of the original never overwrites an older edit")
check(!EditedName.isEdited(u("Kadr (ред.) notes.png")), "marker only counts at the end of the name")

// FrameFit
let screen = CGSize(width: 2000, height: 1125)
let wide = FrameFit.place(ratio: 16.0 / 9, in: screen)
check(abs(wide.midX - 1000) <= 1 && abs(wide.width / wide.height - 16.0 / 9) < 0.01, "16:9 frame is centred with the right proportion (\(wide))")
let tall = FrameFit.place(ratio: 9.0 / 16, in: screen)
check(tall.height <= screen.height * 0.74 && abs(tall.width / tall.height - 9.0 / 16) < 0.01, "9:16 frame fits the height (\(tall))")
let edge = FrameFit.place(ratio: 1, in: screen, center: CGPoint(x: 1990, y: 10))
check(edge.maxX <= 2000 && edge.minY >= 0, "a new proportion near the edge stays on screen")
check(FrameFit.moved(wide, by: CGPoint(x: -9999, y: 9999), in: screen).origin == CGPoint(x: 0, y: screen.height - wide.height), "moving stops at the edges")
let grown = FrameFit.resized(wide, by: 9999, ratio: 16.0 / 9, in: screen)
check(grown.maxX <= 2000.01 && grown.maxY <= 1125.01 && abs(grown.width / grown.height - 16.0 / 9) < 0.01, "resizing keeps proportion and stays on screen")

// VideoSize
let s1 = VideoSize.output(points: CGSize(width: 1000, height: 560), scale: 2, shortSide: 0)
check(s1 == CGSize(width: 2000, height: 1120), "native size keeps the pixels")
let s2 = VideoSize.output(points: CGSize(width: 1512, height: 982), scale: 2, shortSide: 1080)
check(s2.height == 1080 && Int(s2.width) % 2 == 0, "1080p: short side 1080, even width (\(s2))")
let s3 = VideoSize.output(points: CGSize(width: 301, height: 201), scale: 1, shortSide: 0)
check(Int(s3.width) % 2 == 0 && Int(s3.height) % 2 == 0, "odd sizes become even (\(s3))")

// RowSignature: stitching offsets for the scrolling capture
func page(width: Int, height: Int, from top: Int) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for r in 0..<height {
        let row = r + top
        for c in 0..<width {
            var x = UInt32(truncatingIfNeeded: row &* 73_856_093 ^ (c / 6) &* 19_349_663)
            x ^= x >> 13; x = x &* 1_274_126_177; x ^= x >> 16
            let v = UInt8(x & 0xFF)
            let o = (r * width + c) * 4
            bytes[o] = v; bytes[o + 1] = v; bytes[o + 2] = v
        }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}
let a = RowSignature(page(width: 300, height: 400, from: 0))!
check(RowSignature.offset(from: a, to: RowSignature(page(width: 300, height: 400, from: 40))!) == 40, "scrolled 40 px down is found")
check(RowSignature.offset(from: a, to: RowSignature(page(width: 300, height: 400, from: 0))!) == 0, "no scroll gives 0")
check(RowSignature.offset(from: a, to: RowSignature(page(width: 300, height: 400, from: 5000))!) == nil, "unrelated frame is refused, not glued")


// SensitiveText
func kinds(_ t: String) -> [String] { SensitiveText.matches(in: t).map { $0.kind.rawValue } }
check(kinds("Пиши на slava.test@gmail.com сьогодні") == ["email"], "email is found")
check(kinds("Тел. +380 50 123 45 67, дзвони") == ["phone"], "international phone is found")
check(kinds("Дзвінок 050 123 45 67") == ["phone"], "local phone is found")
check(kinds("Картка 4242 4242 4242 4242 діє") == ["card"], "valid card number (Luhn) is found")
check(kinds("Замовлення 1234 5678 9012 3456") == [], "16 digits that fail Luhn are not a card")
check(kinds("Знімок 2026-12-11 21:45, сума 1 250 000") == [], "dates and amounts are left alone")
check(kinds("a@b.co і +380501234567") == ["email", "phone"], "several matches come in text order")

print(failures == 0 ? "\nall checks passed" : "\n\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
