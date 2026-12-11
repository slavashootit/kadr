import AppKit

/// Ruler: freezes the screen, drag between two points to read the distance in pixels.
/// Ends of the line snap to nearby edges in the picture (hold ⌥ to switch that off).
@MainActor
final class Ruler {
    private static var active: Ruler?
    private var windows: [RulerWindow] = []
    private var continuation: CheckedContinuation<Void, Never>?

    static func run() async {
        guard active == nil else { return }
        let shots: [DisplayShot]
        do { shots = try await Capture.shotsOfAllScreens().shots } catch { Capture.report(error); return }
        let r = Ruler()
        active = r
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            r.continuation = c
            for s in shots {
                let w = RulerWindow(shot: s, ruler: r)
                r.windows.append(w)
                w.orderFrontRegardless()
            }
            NSApp.activate(ignoringOtherApps: true)
            let target = r.windows.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? r.windows.first
            target?.makeKey()
            target?.makeFirstResponder(target?.rulerView)
        }
    }

    func finish() {
        guard let c = continuation else { return }
        continuation = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        NSCursor.arrow.set()
        Ruler.active = nil
        c.resume()
    }

    /// Only one display keeps a measurement at a time.
    func clearOthers(except view: RulerView) {
        windows.forEach { if $0.rulerView !== view { $0.rulerView.clear() } }
    }
}

final class RulerWindow: NSWindow {
    let rulerView: RulerView

    init(shot: DisplayShot, ruler: Ruler) {
        rulerView = RulerView(shot: shot, ruler: ruler)
        super.init(contentRect: shot.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        identifier = Exclusion.identifier
        isReleasedWhenClosed = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .black
        isOpaque = true
        hasShadow = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        setFrame(shot.screen.frame, display: false)
        let root = NSView(frame: NSRect(origin: .zero, size: shot.screen.frame.size))
        root.wantsLayer = true
        root.layer?.contents = shot.image
        root.layer?.contentsGravity = .resize
        rulerView.frame = root.bounds
        rulerView.autoresizingMask = [.width, .height]
        root.addSubview(rulerView)
        contentView = root
    }

    required init?(coder: NSCoder) { fatalError() }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class RulerView: NSView {
    let shot: DisplayShot
    weak var ruler: Ruler?
    private var a: CGPoint?
    private var b: CGPoint?
    private var cursor: CGPoint?
    private var dragging = false
    /// 8-bit luminance of the frozen picture, for edge snapping.
    private lazy var gray: (data: [UInt8], w: Int, h: Int) = {
        let w = shot.image.width, h = shot.image.height
        var buf = [UInt8](repeating: 0, count: w * h)
        if let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            ctx.draw(shot.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (buf, w, h)
    }()

    init(shot: DisplayShot, ruler: Ruler) {
        self.shot = shot
        self.ruler = ruler
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    func clear() { a = nil; b = nil; cursor = nil; needsDisplay = true }

    private func local(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    // MARK: Snapping

    /// Luminance at a pixel (clamped to the picture).
    private func lum(_ x: Int, _ y: Int) -> Int {
        let g = gray
        return Int(g.data[min(max(y, 0), g.h - 1) * g.w + min(max(x, 0), g.w - 1)])
    }

    /// Moves a point (in view points) to the strongest nearby edge along each axis.
    private func snapped(_ p: CGPoint) -> CGPoint {
        let s = shot.scale
        let px = Int(p.x * s), py = Int(p.y * s)
        let reach = Int(8 * s)
        var bestX = px, bestXv = 28
        var bestY = py, bestYv = 28
        for dx in -reach...reach {
            let v = abs(lum(px + dx + 1, py) - lum(px + dx - 1, py))
            if v > bestXv || (v == bestXv && abs(dx) < abs(bestX - px)) { bestXv = v; bestX = px + dx }
        }
        for dy in -reach...reach {
            let v = abs(lum(px, py + dy + 1) - lum(px, py + dy - 1))
            if v > bestYv || (v == bestYv && abs(dy) < abs(bestY - py)) { bestYv = v; bestY = py + dy }
        }
        return CGPoint(x: CGFloat(bestX) / s, y: CGFloat(bestY) / s)
    }

    private func point(_ e: NSEvent) -> CGPoint {
        let p = local(e)
        return e.modifierFlags.contains(.option) ? CGPoint(x: p.x.rounded(), y: p.y.rounded()) : snapped(p)
    }

    // MARK: Mouse and keys

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey(); window?.makeFirstResponder(self); mouseMoved(with: event)
    }
    override func mouseExited(with event: NSEvent) { cursor = nil; needsDisplay = true }

    override func mouseMoved(with event: NSEvent) {
        cursor = local(event)
        if window?.isKeyWindow == false { window?.makeKey(); window?.makeFirstResponder(self) }
        ruler?.clearOthers(except: self)
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        a = point(event)
        b = a
        dragging = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let a else { return }
        var p = point(event)
        if event.modifierFlags.contains(.shift) {   // straight line
            if abs(p.x - a.x) >= abs(p.y - a.y) { p.y = a.y } else { p.x = a.x }
        }
        b = p
        cursor = local(event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { dragging = false }
    override func rightMouseDown(with event: NSEvent) { ruler?.finish() }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: ruler?.finish()                      // Esc
        case 8: copyValue()                           // C
        default: super.keyDown(with: event)
        }
    }

    private func copyValue() {
        guard let a, let b else { return }
        let dx = Int(abs(b.x - a.x).rounded()), dy = Int(abs(b.y - a.y).rounded())
        guard dx + dy > 0 else { return }
        let text = dy == 0 ? "\(dx)" : dx == 0 ? "\(dy)" : "\(dx) × \(dy)"
        Clipboard.copy(text: text)
        Task { @MainActor in HUD.show("Скопійовано", detail: "\(text) px") }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.18).setFill()
        bounds.fill(using: .sourceOver)
        if let c = cursor, a == nil || !dragging {
            NSColor.white.withAlphaComponent(0.5).setStroke()
            let cross = NSBezierPath()
            cross.lineWidth = 1
            cross.move(to: CGPoint(x: 0, y: c.y + 0.5)); cross.line(to: CGPoint(x: bounds.width, y: c.y + 0.5))
            cross.move(to: CGPoint(x: c.x + 0.5, y: 0)); cross.line(to: CGPoint(x: c.x + 0.5, y: bounds.height))
            cross.setLineDash([4, 4], count: 2, phase: 0)
            cross.stroke()
        }
        if let a, let b, a != b {
            Brand.keyNS.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 2
            line.lineCapStyle = .round
            line.move(to: a); line.line(to: b)
            // End ticks, perpendicular to the line.
            let len = hypot(b.x - a.x, b.y - a.y)
            let nx = -(b.y - a.y) / len * 7, ny = (b.x - a.x) / len * 7
            for p in [a, b] { line.move(to: CGPoint(x: p.x - nx, y: p.y - ny)); line.line(to: CGPoint(x: p.x + nx, y: p.y + ny)) }
            line.stroke()
            let dx = abs(b.x - a.x), dy = abs(b.y - a.y)
            let s = shot.scale
            var text: String
            if dy < 0.5 { text = "\(Int(dx.rounded())) px" }
            else if dx < 0.5 { text = "\(Int(dy.rounded())) px" }
            else { text = "\(Int(dx.rounded())) × \(Int(dy.rounded())) px · \(Int(len.rounded())) по лінії" }
            if s > 1 { text += "  (\(Int((dx * s).rounded())) × \(Int((dy * s).rounded())) фіз.)" }
            pill(text, at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + 22), fill: Brand.keyNS, ink: Brand.inkNS)
        }
        let menuBar = max(0, shot.screen.frame.maxY - shot.screen.visibleFrame.maxY)
        if NSMouseInRect(NSEvent.mouseLocation, shot.screen.frame, false) {
            pill("Тягни — вимір · ⇧ рівно · ⌥ без прилипання · C — копіювати · Esc — вийти",
                 at: CGPoint(x: bounds.midX, y: menuBar + 28), fill: NSColor.black.withAlphaComponent(0.72), ink: .white)
        }
    }

    private func pill(_ text: String, at p: CGPoint, fill: NSColor, ink: NSColor) {
        let s = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: ink])
        let size = s.size()
        var r = CGRect(x: p.x - size.width / 2 - 8, y: p.y - size.height / 2 - 4, width: size.width + 16, height: size.height + 8)
        r.origin.x = min(max(r.minX, 4), bounds.width - r.width - 4)
        r.origin.y = min(max(r.minY, 4), bounds.height - r.height - 4)
        fill.setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        s.draw(at: CGPoint(x: r.minX + 8, y: r.minY + 4))
    }
}
