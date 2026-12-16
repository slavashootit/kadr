import CoreGraphics

/// Geometry of the ready-made frame that appears when a proportion is picked. Top-left coordinates.
public enum FrameFit {
    /// Largest frame of `ratio` (width / height) within `share` of the screen, centred on `center` (screen centre if nil).
    public static func place(ratio: CGFloat, in size: CGSize, center: CGPoint? = nil, share: CGFloat = 0.74) -> CGRect {
        let h = min(size.height * share, size.width * share / ratio).rounded(.down)
        let w = (h * ratio).rounded(.down)
        let c = center ?? CGPoint(x: size.width / 2, y: size.height / 2)
        return moved(CGRect(x: (c.x - w / 2).rounded(), y: (c.y - h / 2).rounded(), width: w, height: h), by: .zero, in: size)
    }

    /// The frame shifted by `d`, never leaving the screen.
    public static func moved(_ r: CGRect, by d: CGPoint, in size: CGSize) -> CGRect {
        CGRect(x: min(max(r.minX + d.x, 0), max(size.width - r.width, 0)),
               y: min(max(r.minY + d.y, 0), max(size.height - r.height, 0)),
               width: r.width, height: r.height)
    }

    /// Width changed by `delta` keeping the proportion, top-left corner fixed, never leaving the screen.
    public static func resized(_ r: CGRect, by delta: CGFloat, ratio: CGFloat, in size: CGSize) -> CGRect {
        let maxW = min(size.width - r.minX, (size.height - r.minY) * ratio)
        let w = min(max(r.width + delta, 32), maxW)
        return CGRect(x: r.minX, y: r.minY, width: w, height: w / ratio)
    }
}
