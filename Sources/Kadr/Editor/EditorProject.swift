import AppKit
import KadrLogic

/// The editable side of a saved screenshot: "<name>.kadr" lies next to "<name>.png" and keeps the annotations,
/// crop and background, so "Редагувати" later opens the layers instead of the flattened picture.
/// The clean base picture is either the original file next to it, or (a fresh capture that had no file) embedded.
struct EditorProject: Codable {
    var v = 1
    /// File name of the untouched original in the same folder, when there is one.
    var baseFile: String?
    /// PNG of the clean picture when there was no original file.
    var baseData: Data?
    var scale: CGFloat
    /// Byte size of the flattened file when this was written: a different size means it was edited elsewhere.
    var flatSize: Int
    var crop: [Double]
    var background: Background
    var annotations: [Record]

    struct Background: Codable {
        var enabled: Bool
        var padding: Double
        var cornerRadius: Double
        var shadow: Bool
        var preset: Int
    }

    struct Record: Codable {
        var kind: String
        var color: [Double]
        var width: Double
        var start: [Double]
        var end: [Double]
        var points: [[Double]]
        var text: String
        var number: Int
        var unit: Double
    }

    static let ext = "kadr"

    static func url(for flat: URL) -> URL { flat.deletingPathExtension().appendingPathExtension(ext) }

    static func existing(for flat: URL) -> URL? {
        let u = url(for: flat)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    // MARK: Writing

    @MainActor
    static func write(model: EditorModel, flat: URL, original: URL?) {
        let size = (try? FileManager.default.attributesOfItem(atPath: flat.path)[.size] as? Int) ?? 0
        var p = EditorProject(baseFile: nil, baseData: nil, scale: model.scale, flatSize: size,
                              crop: [model.crop.minX, model.crop.minY, model.crop.width, model.crop.height],
                              background: Background(enabled: model.background.enabled, padding: model.background.padding,
                                                     cornerRadius: model.background.cornerRadius, shadow: model.background.shadow,
                                                     preset: model.background.preset),
                              annotations: model.annotations.map(Record.init))
        if let original, original != flat, FileManager.default.fileExists(atPath: original.path),
           original.deletingLastPathComponent().standardizedFileURL == flat.deletingLastPathComponent().standardizedFileURL {
            p.baseFile = original.lastPathComponent
        } else if let existing = existing(for: flat), let old = try? JSONDecoder().decode(EditorProject.self, from: Data(contentsOf: existing)),
                  old.baseFile != nil || old.baseData != nil {
            // Saving again keeps the same clean base.
            p.baseFile = old.baseFile
            p.baseData = old.baseData
        } else {
            p.baseData = pngData(model.base)
        }
        // No annotations, no crop, no background: nothing to keep editable.
        if p.annotations.isEmpty, !p.background.enabled, model.crop == model.imageRect {
            try? FileManager.default.removeItem(at: url(for: flat))
            return
        }
        if let data = try? JSONEncoder().encode(p) { try? data.write(to: url(for: flat), options: .atomic) }
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    // MARK: Reading

    /// The clean base picture and the saved layers for an edited file, or nil when there is no valid project.
    static func load(for flat: URL) -> (project: EditorProject, base: CGImage)? {
        guard let file = existing(for: flat), let data = try? Data(contentsOf: file),
              let p = try? JSONDecoder().decode(EditorProject.self, from: data), p.v == 1 else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: flat.path)[.size] as? Int) ?? -1
        guard size == p.flatSize else { return nil }   // the picture was changed outside Kadr
        var imageData: Data?
        if let name = p.baseFile {
            let dir = flat.deletingLastPathComponent()
            imageData = try? Data(contentsOf: dir.appendingPathComponent(name))
            if imageData == nil {
                // The auto-archive may have moved the original into "Архів/<рік-місяць>/".
                let archive = dir.appendingPathComponent("Архів", isDirectory: true)
                for month in (try? FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil)) ?? [] {
                    if let d = try? Data(contentsOf: month.appendingPathComponent(name)) { imageData = d; break }
                }
            }
        }
        else { imageData = p.baseData }
        guard let imageData, let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return (p, img)
    }
}

extension EditorProject.Record {
    @MainActor
    init(_ a: Annotation) {
        kind = a.kind.name
        color = (a.color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? a.color.components ?? [1, 0, 0, 1]).map(Double.init)
        width = Double(a.width)
        start = [a.start.x, a.start.y].map(Double.init)
        end = [a.end.x, a.end.y].map(Double.init)
        points = a.points.map { [Double($0.x), Double($0.y)] }
        text = a.text
        number = a.number
        unit = Double(a.unit)
    }

    func annotation() -> Annotation? {
        guard let k = Annotation.Kind(name: kind), start.count == 2, end.count == 2 else { return nil }
        let c = color.count >= 3 ? color : [1, 0, 0, 1]
        var a = Annotation(kind: k, color: CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: c.count > 3 ? c[3] : 1),
                           width: CGFloat(width), start: CGPoint(x: start[0], y: start[1]), end: CGPoint(x: end[0], y: end[1]))
        a.points = points.compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
        a.text = text
        a.number = number
        a.unit = CGFloat(unit)
        return a
    }
}

extension Annotation.Kind {
    private static let names: [(Annotation.Kind, String)] = [
        (.arrow, "arrow"), (.line, "line"), (.rect, "rect"), (.filledRect, "filledRect"), (.ellipse, "ellipse"),
        (.pen, "pen"), (.highlighter, "highlighter"), (.text, "text"), (.counter, "counter"),
        (.pixelate, "pixelate"), (.blur, "blur"), (.spotlight, "spotlight"),
    ]
    var name: String { Self.names.first { $0.0 == self }!.1 }
    init?(name: String) {
        guard let k = Self.names.first(where: { $0.1 == name })?.0 else { return nil }
        self = k
    }
}

extension EditorModel {
    /// Puts saved layers back (called right after the model is made from the clean base).
    func restore(_ p: EditorProject) {
        annotations = p.annotations.compactMap { $0.annotation() }
        if p.crop.count == 4 { crop = CGRect(x: p.crop[0], y: p.crop[1], width: p.crop[2], height: p.crop[3]).intersection(imageRect) }
        background = BackgroundStyle(enabled: p.background.enabled, padding: CGFloat(p.background.padding),
                                     cornerRadius: CGFloat(p.background.cornerRadius), shadow: p.background.shadow, preset: p.background.preset)
        dirty = false
    }
}
