import CoreGraphics

/// Per-row luminance samples used to find how far content moved between two frames.
public struct RowSignature: Sendable {
    public let rows: Int
    public let cols: Int
    public let data: [Float]

    public init?(_ image: CGImage, cols: Int = 96) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        let c = min(cols, w)
        var d = [Float](repeating: 0, count: h * c)
        for r in 0..<h {
            let rowBase = r * w * 4
            for i in 0..<c {
                let x = (i * w + w / 2) / c
                let o = rowBase + x * 4
                d[r * c + i] = 0.299 * Float(buf[o]) + 0.587 * Float(buf[o + 1]) + 0.114 * Float(buf[o + 2])
            }
        }
        rows = h
        self.cols = c
        data = d
    }

    private func variance(rows start: Int, count: Int) -> Float {
        var sum: Float = 0, sq: Float = 0
        let n = Float(count * cols)
        for r in start..<(start + count) {
            for i in 0..<cols { let v = data[r * cols + i]; sum += v; sq += v * v }
        }
        let mean = sum / n
        return sq / n - mean * mean
    }

    /// Vertical scroll distance in pixels from `p` to `f` (content moved up), or nil if no confident match.
    public static func offset(from p: RowSignature, to f: RowSignature) -> Int? {
        guard p.rows == f.rows, p.cols == f.cols, p.rows > 60 else { return nil }
        let h = p.rows, cols = p.cols
        let t = max(16, min(64, h / 8))
        // Pick a template band in the previous frame that has some texture.
        var tStart: Int?
        for frac in [0.6, 0.45, 0.75, 0.3] {
            let s = Int(Double(h) * frac)
            if s + t < h, p.variance(rows: s, count: t) > 20 { tStart = s; break }
        }
        guard let ts = tStart else { return nil }

        var bestErr = Float.infinity
        var bestY = ts
        // y = template position in the new frame; scanning from ts downwards prefers small offsets on ties.
        for y in stride(from: ts, through: 0, by: -1) {
            var err: Float = 0
            for k in 0..<t {
                let pr = (ts + k) * cols, fr = (y + k) * cols
                for i in 0..<cols { err += abs(p.data[pr + i] - f.data[fr + i]) }
                if err >= bestErr { break }
            }
            if err < bestErr { bestErr = err; bestY = y }
        }
        let meanErr = bestErr / Float(t * cols)
        guard meanErr < 4 else { return nil }
        return ts - bestY
    }
}
