import CoreGraphics

/// Recorded video size: the area in pixels, optionally scaled so its short side is `shortSide` (0 = native).
/// Sides are even, as H.264/HEVC encoders require.
public enum VideoSize {
    public static func output(points: CGSize, scale: CGFloat, shortSide: Int) -> CGSize {
        var w = points.width * scale, h = points.height * scale
        if shortSide > 0, min(w, h) > 0 {
            let k = CGFloat(shortSide) / min(w, h)
            w *= k; h *= k
        }
        func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded() * 2) }
        return CGSize(width: even(w), height: even(h))
    }
}
