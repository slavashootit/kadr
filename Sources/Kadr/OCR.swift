import AppKit
import KadrLogic
import Vision

enum OCR {
    /// Recognized text (Ukrainian + English) plus any QR/barcode payloads.
    static func recognize(_ image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = true
            if let supported = try? text.supportedRecognitionLanguages() {
                let wanted = ["uk-UA", "en-US", "pl-PL", "de-DE"].filter { supported.contains($0) }
                if !wanted.isEmpty { text.recognitionLanguages = wanted }
            }
            let codes = VNDetectBarcodesRequest()
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([text, codes])

            let observations = text.results ?? []
            // Group into lines top-to-bottom, left-to-right (Vision uses bottom-left normalized coords).
            let sorted = observations.sorted {
                let a = $0.boundingBox, b = $1.boundingBox
                if abs(a.midY - b.midY) > min(a.height, b.height) * 0.5 { return a.midY > b.midY }
                return a.minX < b.minX
            }
            var lines: [String] = []
            var lastY: CGFloat?
            var lastH: CGFloat = 0
            for o in sorted {
                guard let s = o.topCandidates(1).first?.string else { continue }
                let y = o.boundingBox.midY
                if let ly = lastY, abs(ly - y) < min(lastH, o.boundingBox.height) * 0.5, !lines.isEmpty {
                    lines[lines.count - 1] += "  " + s
                } else {
                    lines.append(s)
                }
                lastY = y
                lastH = o.boundingBox.height
            }
            let payloads = (codes.results ?? []).compactMap { $0.payloadStringValue }
            var out = lines.joined(separator: "\n")
            if !payloads.isEmpty { out += (out.isEmpty ? "" : "\n\n") + payloads.joined(separator: "\n") }
            return out
        }.value
    }

    /// Places of emails, phone numbers and card numbers on the picture, as pixel rects (top-left origin).
    static func sensitiveRegions(in image: CGImage) async throws -> [(rect: CGRect, kind: SensitiveText.Kind)] {
        try await Task.detached(priority: .userInitiated) {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = false   // numbers and addresses must stay as printed
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
            let w = CGFloat(image.width), h = CGFloat(image.height)
            var out: [(CGRect, SensitiveText.Kind)] = []
            for o in req.results ?? [] {
                guard let cand = o.topCandidates(1).first else { continue }
                for m in SensitiveText.matches(in: cand.string) {
                    guard let box = try? cand.boundingBox(for: m.range)?.boundingBox else { continue }
                    let r = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
                    out.append((r.insetBy(dx: -4, dy: -3).intersection(CGRect(x: 0, y: 0, width: w, height: h)), m.kind))
                }
            }
            return out
        }.value
    }

    @MainActor
    static func copyText(from image: CGImage) async {
        do {
            let text = try await recognize(image)
            guard !text.isEmpty else { HUD.error("Текст не знайдено"); return }
            Clipboard.copy(text: text)
            HUD.show("Текст скопійовано", symbol: "text.viewfinder", detail: String(text.prefix(160)), seconds: 2.6)
        } catch {
            HUD.error("OCR не вдався: \(error.localizedDescription)")
        }
    }
}
