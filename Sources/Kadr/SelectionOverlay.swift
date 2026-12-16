import AppKit
import KadrLogic
import ScreenCaptureKit

enum SelectionResult {
    /// rect is in display-local top-left points; image is the frozen full-display shot.
    case area(screen: NSScreen, rect: CGRect, shot: DisplayShot)
    case window(WindowCandidate, screen: NSScreen)
}

/// Freezes every display and lets the user drag an area or (Space) pick a window.
@MainActor
final class SelectionController {
    enum Mode { case area, window }

    private(set) var mode: Mode
    let allowWindowMode: Bool
    let hint: String?
    private(set) var candidates: [WindowCandidate] = []
    private var overlays: [SelectionOverlayWindow] = []
    private var continuation: CheckedContinuation<SelectionResult?, Never>?
    let aspect = AspectState()
    private let bar = AspectBar()
    private var barScreen: NSScreen?

    private init(mode: Mode, allowWindowMode: Bool, hint: String?) {
        self.mode = mode
        self.allowWindowMode = allowWindowMode
        self.hint = hint
    }

    static func run(mode: Mode = .area, allowWindowMode: Bool = true, hint: String? = nil) async -> SelectionResult? {
        let c = SelectionController(mode: mode, allowWindowMode: allowWindowMode, hint: hint)
        return await c.start()
    }

    private func start() async -> SelectionResult? {
        let shots: [DisplayShot]
        do {
            let r = try await Capture.shotsOfAllScreens()
            shots = r.shots
            candidates = Capture.windowCandidates(r.content)
        } catch {
            Capture.report(error)
            return nil
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<SelectionResult?, Never>) in
            continuation = cont
            for shot in shots {
                let w = SelectionOverlayWindow(shot: shot, controller: self)
                overlays.append(w)
                w.orderFrontRegardless()
            }
            NSApp.activate(ignoringOtherApps: true)
            barScreen = NSScreen.withMouse
            aspect.onChange = { [weak self] in self?.aspectChanged() }
            if mode == .area, let s = barScreen { bar.show(on: s, state: aspect) }
            let target = overlays.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? overlays.first
            if let target {
                target.makeKey()
                target.makeFirstResponder(target.selectionView)
            }
        }
    }

    func toggleMode() {
        guard allowWindowMode else { return }
        mode = mode == .area ? .window : .area
        if mode == .area, let s = barScreen { bar.show(on: s, state: aspect) } else { bar.hide() }
        overlays.forEach { $0.selectionView.modeChanged() }
    }

    /// Mid-drag the frame being drawn follows the new proportion; otherwise a ready frame appears on the screen with the pointer.
    private func aspectChanged() {
        if let drawing = overlays.first(where: { $0.selectionView.isDragging }) {
            drawing.selectionView.followAspect()
            return
        }
        let target = overlays.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? overlays.first
        for o in overlays { o.selectionView.placeFrame(o === target ? aspect.aspect.ratio : nil) }
    }

    func candidate(atGlobal p: CGPoint) -> WindowCandidate? {
        candidates.first { $0.frame.contains(p) }
    }

    func mouseMoved(on view: SelectionView) {
        for o in overlays where o.selectionView !== view { o.selectionView.clearCursor() }
    }

    func finish(_ result: SelectionResult?) {
        guard let cont = continuation else { return }
        continuation = nil
        bar.hide()
        aspect.onChange = nil
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        NSCursor.arrow.set()
        cont.resume(returning: result)
    }
}

final class SelectionOverlayWindow: NSWindow {
    let selectionView: SelectionView

    init(shot: DisplayShot, controller: SelectionController) {
        selectionView = SelectionView(shot: shot, controller: controller)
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
        selectionView.frame = root.bounds
        selectionView.autoresizingMask = [.width, .height]
        root.addSubview(selectionView)
        contentView = root
    }

    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SelectionView: NSView {
    let shot: DisplayShot
    weak var controller: SelectionController?
    private let cgOrigin: CGPoint
    private var cursor: CGPoint?
    private var dragStart: CGPoint?
    private var selection: CGRect?
    /// Arrow keys during a drag: `nudge` moves the whole frame, `grow` moves only the moving corner.
    private var nudge = CGPoint.zero
    private var grow = CGPoint.zero
    private var rawEnd = CGPoint.zero
    private var hovered: WindowCandidate?
    /// The selection is a ready-made frame from the proportions bar: it waits for a click or ⏎ instead of a drag.
    private var ready = false
    private enum Drag {
        case draw
        case redraw(previous: CGRect)          // started outside a ready frame
        case move(from: CGRect)
        case resize(offset: CGPoint)           // corner minus pointer, so grabbing doesn't jump
    }
    private var drag: Drag = .draw
    private var pressPoint = CGPoint.zero
    private var dragged = false
    private static let reach: CGFloat = 14     // how far from a corner a press still grabs it
    private lazy var nsImage = NSImage(cgImage: shot.image, size: bounds.size)

    init(shot: DisplayShot, controller: SelectionController) {
        self.shot = shot
        self.controller = controller
        cgOrigin = CGDisplayBounds(shot.screen.displayID).origin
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

    var isDragging: Bool { dragStart != nil }

    override func cursorUpdate(with event: NSEvent) { currentCursor.set() }
    private var currentCursor: NSCursor {
        if controller?.mode == .window { return .pointingHand }
        guard ready, let sel = selection, let c = cursor else { return .crosshair }
        if let k = corner(at: c, of: sel) {
            let position: NSCursor.FrameResizePosition = k.x == sel.minX
                ? (k.y == sel.minY ? .topLeft : .bottomLeft)
                : (k.y == sel.minY ? .topRight : .bottomRight)
            return .frameResize(position: position, directions: .all)
        }
        return sel.contains(c) ? .openHand : .crosshair
    }

    private func corners(of r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    private func corner(at p: CGPoint, of r: CGRect) -> CGPoint? {
        corners(of: r).first { abs($0.x - p.x) <= Self.reach && abs($0.y - p.y) <= Self.reach }
    }

    /// Show a ready frame of this proportion (nil removes it). A moved frame keeps its place.
    func placeFrame(_ ratio: CGFloat?) {
        guard mode == .area, let ratio else {
            if ready { ready = false; selection = nil; needsDisplay = true }
            return
        }
        let center = ready ? selection.map { CGPoint(x: $0.midX, y: $0.midY) } : nil
        selection = FrameFit.place(ratio: ratio, in: bounds.size, center: center)
        ready = true
        needsDisplay = true
    }

    private var mode: SelectionController.Mode { controller?.mode ?? .area }

    private func local(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    private func global(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + cgOrigin.x, y: p.y + cgOrigin.y) }
    private func localRect(fromGlobal r: CGRect) -> CGRect { r.offsetBy(dx: -cgOrigin.x, dy: -cgOrigin.y) }

    func clearCursor() {
        guard cursor != nil || hovered != nil else { return }
        cursor = nil
        hovered = nil
        needsDisplay = true
    }

    func modeChanged() {
        selection = nil
        dragStart = nil
        ready = false
        if let c = cursor { hovered = controller?.candidate(atGlobal: global(c)) }
        currentCursor.set()
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) { clearCursor() }

    override func mouseMoved(with event: NSEvent) {
        cursor = local(event)
        if window?.isKeyWindow == false { window?.makeKey(); window?.makeFirstResponder(self) }
        controller?.mouseMoved(on: self)
        if mode == .window, let c = cursor { hovered = controller?.candidate(atGlobal: global(c)) }
        currentCursor.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = local(event)
        dragStart = p
        pressPoint = p
        dragged = false
        cursor = p
        nudge = .zero
        grow = .zero
        rawEnd = p
        drag = .draw
        if mode == .area {
            if ready, let sel = selection {
                if let k = corner(at: p, of: sel) {
                    // Resize: the opposite corner becomes the drag start.
                    dragStart = CGPoint(x: k.x == sel.minX ? sel.maxX : sel.minX, y: k.y == sel.minY ? sel.maxY : sel.minY)
                    rawEnd = k
                    drag = .resize(offset: CGPoint(x: k.x - p.x, y: k.y - p.y))
                } else if sel.contains(p) {
                    drag = .move(from: sel)
                    NSCursor.closedHand.set()
                } else {
                    drag = .redraw(previous: sel)
                }
            } else {
                selection = CGRect(origin: p, size: .zero)
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .area, dragStart != nil else { return }
        let p = local(event)
        // A shaky click must stay a click.
        if !dragged, hypot(p.x - pressPoint.x, p.y - pressPoint.y) < 3 { return }
        dragged = true
        switch drag {
        case .move(let from):
            selection = FrameFit.moved(from, by: CGPoint(x: p.x - pressPoint.x, y: p.y - pressPoint.y), in: bounds.size)
            cursor = p
            needsDisplay = true
            return
        case .resize(let offset):
            rawEnd = CGPoint(x: p.x + offset.x, y: p.y + offset.y)
        case .redraw:
            ready = false
            rawEnd = p
        case .draw:
            rawEnd = p
        }
        recomputeSelection(shift: event.modifierFlags.contains(.shift))
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    /// Frame from the drag start to the pointer, plus arrow-key nudges, forced to the chosen proportions.
    private func recomputeSelection(shift: Bool = false) {
        guard let start = dragStart else { return }
        let s = clamp(CGPoint(x: start.x + nudge.x, y: start.y + nudge.y))
        var p = clamp(CGPoint(x: rawEnd.x + nudge.x + grow.x, y: rawEnd.y + nudge.y + grow.y))
        let dx = p.x - s.x, dy = p.y - s.y
        let sx: CGFloat = dx >= 0 ? 1 : -1, sy: CGFloat = dy >= 0 ? 1 : -1
        if let r = controller?.aspect.aspect.ratio {
            var w = max(abs(dx), abs(dy) * r)
            var h = w / r
            let maxW = sx > 0 ? bounds.width - s.x : s.x
            let maxH = sy > 0 ? bounds.height - s.y : s.y
            let k = min(1, maxW / max(w, 0.001), maxH / max(h, 0.001))
            w *= k; h *= k
            p = CGPoint(x: s.x + sx * w, y: s.y + sy * h)
        } else if shift {   // square
            let side = min(max(abs(dx), abs(dy)), sx > 0 ? bounds.width - s.x : s.x, sy > 0 ? bounds.height - s.y : s.y)
            p = CGPoint(x: s.x + sx * side, y: s.y + sy * side)
        }
        cursor = p
        selection = CGRect(p1: s, p2: p)
        needsDisplay = true
    }

    /// The proportion was changed with R while dragging.
    func followAspect() {
        if case .move = drag { return }
        recomputeSelection()
    }

    private func nudgeKey(_ event: NSEvent) -> Bool {
        guard mode == .area, dragStart != nil || ready else { return false }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var d = CGPoint.zero
        switch Int(event.keyCode) {
        case 123: d.x = -step
        case 124: d.x = step
        case 125: d.y = step     // view is flipped: down = +y
        case 126: d.y = -step
        default: return false
        }
        let resizing = event.modifierFlags.contains(.option)
        if dragStart == nil {
            // A ready frame with no button held: move it, or resize it with ⌥.
            guard let sel = selection else { return true }
            if resizing, let r = controller?.aspect.aspect.ratio {
                selection = FrameFit.resized(sel, by: d.x != 0 ? d.x : d.y * r, ratio: r, in: bounds.size)
            } else {
                selection = FrameFit.moved(sel, by: d, in: bounds.size)
            }
            needsDisplay = true
            return true
        }
        if case .move = drag { return true }
        if resizing { grow.x += d.x; grow.y += d.y } else { nudge.x += d.x; nudge.y += d.y }
        recomputeSelection()
        return true
    }

    override func mouseUp(with event: NSEvent) {
        let p = local(event)
        defer { dragStart = nil }
        if mode == .window {
            if let h = controller?.candidate(atGlobal: global(p)) { controller?.finish(.window(h, screen: shot.screen)) }
            return
        }
        switch drag {
        case .move where !dragged:                  // click inside the ready frame: take it
            break
        case .move, .resize:                        // moved or resized: keep waiting
            selection = selection?.integral
            cursor = p
            currentCursor.set()
            needsDisplay = true
            return
        case .redraw(let previous):
            // A plain click or a tiny drag outside keeps the ready frame.
            if !dragged || (selection?.width ?? 0) < 4 || (selection?.height ?? 0) < 4 {
                selection = previous
                ready = true
                needsDisplay = true
                return
            }
        case .draw:
            break
        }
        if let sel = selection, sel.width >= 4, sel.height >= 4 {
            controller?.finish(.area(screen: shot.screen, rect: sel.integral, shot: shot))
        } else if controller?.allowWindowMode == true, let h = controller?.candidate(atGlobal: global(p)) {
            // A plain click captures the window under the cursor.
            controller?.finish(.window(h, screen: shot.screen))
        } else {
            controller?.finish(.area(screen: shot.screen, rect: bounds, shot: shot))
        }
    }

    override func rightMouseDown(with event: NSEvent) { controller?.finish(nil) }

    override func keyDown(with event: NSEvent) {
        if nudgeKey(event) { return }
        switch Int(event.keyCode) {
        case 15 where mode == .area: controller?.aspect.cycle() // R: next proportion
        case 53: controller?.finish(nil)                        // Esc
        case 49: controller?.toggleMode()                       // Space
        case 36, 76:                                            // Return: the ready frame, else the whole screen
            let rect = ready ? selection?.integral : nil
            controller?.finish(.area(screen: shot.screen, rect: rect ?? bounds, shot: shot))
        default: super.keyDown(with: event)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSColor.black.withAlphaComponent(0.32)
        if mode == .window {
            let path = NSBezierPath(rect: bounds)
            if let h = hovered {
                let r = localRect(fromGlobal: h.frame)
                path.append(NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10))
                path.windingRule = .evenOdd
                dim.setFill(); path.fill()
                NSColor.systemBlue.withAlphaComponent(0.18).setFill()
                NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
                NSColor.systemBlue.setStroke()
                let b = NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 9, yRadius: 9)
                b.lineWidth = 3
                b.stroke()
                let label = h.title.isEmpty ? h.appName : "\(h.appName) — \(h.title)"
                drawPill("\(label)   \(Int(r.width)) × \(Int(r.height))", at: CGPoint(x: r.midX, y: r.midY), centered: true)
            } else {
                dim.setFill(); path.fill()
            }
            drawHint("Клік — знімок вікна · Пробіл — область · Esc — скасувати")
            return
        }

        if let sel = selection, sel.width > 0 || sel.height > 0 {
            let path = NSBezierPath(rect: bounds)
            path.append(NSBezierPath(rect: sel))
            path.windingRule = .evenOdd
            dim.setFill(); path.fill()
            NSColor.white.setStroke()
            let b = NSBezierPath(rect: sel.insetBy(dx: -0.5, dy: -0.5))
            b.lineWidth = 1
            b.stroke()
            let px = CGSize(width: sel.width * shot.scale, height: sel.height * shot.scale)
            let labelY = sel.maxY + 16 < bounds.height ? sel.maxY + 16 : sel.maxY - 16
            drawPill("\(Int(sel.width)) × \(Int(sel.height))  ·  \(Int(px.width))×\(Int(px.height)) px", at: CGPoint(x: sel.midX, y: labelY), centered: true)
            if ready {
                for k in corners(of: sel) {
                    let box = NSBezierPath(roundedRect: CGRect(x: k.x - 5, y: k.y - 5, width: 10, height: 10), xRadius: 2.5, yRadius: 2.5)
                    NSColor.white.setFill(); box.fill()
                    NSColor.black.withAlphaComponent(0.5).setStroke(); box.lineWidth = 1; box.stroke()
                }
                drawHint((controller?.hint.map { $0 + " · " } ?? "") + "Клік або ⏎ — вибрати рамку · тягни — перемістити · кути — розмір · Esc")
            }
        } else {
            dim.setFill(); bounds.fill(using: .sourceOver)
            if let c = cursor {
                NSColor.white.withAlphaComponent(0.55).setStroke()
                let cross = NSBezierPath()
                cross.lineWidth = 1
                cross.move(to: CGPoint(x: 0, y: c.y + 0.5)); cross.line(to: CGPoint(x: bounds.width, y: c.y + 0.5))
                cross.move(to: CGPoint(x: c.x + 0.5, y: 0)); cross.line(to: CGPoint(x: c.x + 0.5, y: bounds.height))
                cross.setLineDash([4, 4], count: 2, phase: 0)
                cross.stroke()
            }
            drawHint((controller?.hint.map { $0 + " · " } ?? "") + "Тягни — область · Клік — вікно · Пробіл — режим вікна · ⏎ — весь екран · Esc")
        }
        if let c = cursor, Prefs.showMagnifier, !ready || dragStart != nil { drawLoupe(at: c) }
    }

    private func drawLoupe(at c: CGPoint) {
        let cells = 15, zoom: CGFloat = 8
        let size = CGFloat(cells) * zoom
        var origin = CGPoint(x: c.x + 24, y: c.y + 24)
        if origin.x + size > bounds.width { origin.x = c.x - 24 - size }
        if origin.y + size + 26 > bounds.height { origin.y = c.y - 24 - size - 26 }
        let box = CGRect(origin: origin, size: CGSize(width: size, height: size))

        let s = shot.scale
        let src = CGRect(x: c.x * s - CGFloat(cells / 2), y: c.y * s - CGFloat(cells / 2), width: CGFloat(cells), height: CGFloat(cells))
        // NSImage source rects are bottom-left based.
        let srcNS = CGRect(x: src.minX / s, y: (CGFloat(shot.image.height) - src.maxY) / s, width: src.width / s, height: src.height / s)

        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 10
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        shadow.set()
        NSColor.black.setFill(); clip.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        NSGraphicsContext.current?.imageInterpolation = .none
        nsImage.draw(in: box, from: srcNS, operation: .copy, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none.rawValue])
        // Grid + center pixel
        NSColor.white.withAlphaComponent(0.12).setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 0.5
        for i in 1..<cells {
            let o = CGFloat(i) * zoom
            grid.move(to: CGPoint(x: box.minX + o, y: box.minY)); grid.line(to: CGPoint(x: box.minX + o, y: box.maxY))
            grid.move(to: CGPoint(x: box.minX, y: box.minY + o)); grid.line(to: CGPoint(x: box.maxX, y: box.minY + o))
        }
        grid.stroke()
        let mid = CGRect(x: box.minX + CGFloat(cells / 2) * zoom, y: box.minY + CGFloat(cells / 2) * zoom, width: zoom, height: zoom)
        NSColor.white.setStroke()
        let m = NSBezierPath(rect: mid); m.lineWidth = 1.5; m.stroke()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.8).setStroke()
        let border = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        border.lineWidth = 1
        border.stroke()

        var hex = ""
        if let rgb = pixelColor(atPixel: CGPoint(x: c.x * s, y: c.y * s)) { hex = "  " + rgb }
        drawPill("\(Int(c.x)), \(Int(c.y))\(hex)", at: CGPoint(x: box.midX, y: box.maxY + 14), centered: true)
    }

    private func pixelColor(atPixel p: CGPoint) -> String? {
        guard let one = shot.image.cropping(to: CGRect(x: Int(p.x), y: Int(p.y), width: 1, height: 1)) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return String(format: "#%02X%02X%02X", px[0], px[1], px[2])
    }

    private func drawPill(_ text: String, at p: CGPoint, centered: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        var r = CGRect(x: p.x - size.width / 2 - 8, y: p.y - size.height / 2 - 4, width: size.width + 16, height: size.height + 8)
        r.origin.x = min(max(r.minX, 4), bounds.width - r.width - 4)
        r.origin.y = min(max(r.minY, 4), bounds.height - r.height - 4)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        s.draw(at: CGPoint(x: r.minX + 8, y: r.minY + 4))
    }

    /// At the top, just under the menu bar: at the bottom it sat on the Dock.
    private func drawHint(_ text: String) {
        guard NSMouseInRect(NSEvent.mouseLocation, shot.screen.frame, false) else { return }
        let menuBar = max(0, shot.screen.frame.maxY - shot.screen.visibleFrame.maxY)
        drawPill(text, at: CGPoint(x: bounds.midX, y: menuBar + 28), centered: true)
    }
}

@MainActor
extension SelectionResult {
    /// Screen plus display-local top-left rect, for recording/scrolling (window -> its visible frame).
    var screenAndRect: (NSScreen, CGRect) {
        switch self {
        case .area(let s, let r, _):
            return (s, r)
        case .window(let c, let s):
            let origin = CGDisplayBounds(s.displayID).origin
            let r = c.frame.offsetBy(dx: -origin.x, dy: -origin.y).intersection(CGRect(origin: .zero, size: s.frame.size))
            return (s, r)
        }
    }
}
