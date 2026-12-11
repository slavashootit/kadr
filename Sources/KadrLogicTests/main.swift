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

print(failures == 0 ? "\nall checks passed" : "\n\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
