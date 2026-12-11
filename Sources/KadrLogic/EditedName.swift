import Foundation

/// Where an edited screenshot is saved: next to the original as "<name> (ред.).<ext>", so the clean capture survives.
/// Saving an edit again (its name already ends in "(ред.)" or "(ред. N)") updates that file in place.
public enum EditedName {
    public static let marker = "ред."
    /// Formats Kadr can write; anything else (HEIC, TIFF, WebP…) is saved as PNG with a matching extension.
    public static let writable: Set<String> = ["png", "jpg", "jpeg"]

    public static func isEdited(_ url: URL) -> Bool {
        let base = url.deletingPathExtension().lastPathComponent
        return base.range(of: #" \(ред\.( \d+)?\)$"#, options: .regularExpression) != nil
    }

    public static func url(for original: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let dir = original.deletingLastPathComponent()
        let base = original.deletingPathExtension().lastPathComponent
        let ext = original.pathExtension.lowercased()
        let outExt = writable.contains(ext) ? ext : "png"
        if isEdited(original) { return dir.appendingPathComponent("\(base).\(outExt)") }
        var candidate = dir.appendingPathComponent("\(base) (\(marker)).\(outExt)")
        var n = 2
        while exists(candidate) {
            candidate = dir.appendingPathComponent("\(base) (\(marker) \(n)).\(outExt)")
            n += 1
        }
        return candidate
    }
}
