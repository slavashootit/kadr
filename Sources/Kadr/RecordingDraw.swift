import AppKit
import SwiftUI

/// Drawing on the screen while recording: arrows, frames and a pencil that fade after a few seconds.
/// The overlay window is NOT excluded from capture, so everything drawn lands in the video.
@MainActor
final class RecordingDraw: ObservableObject {
    static let shared = RecordingDraw()

    enum Tool: String, CaseIterable, Identifiable {
        case arrow, rect, pen
        var id: String { rawValue }
        var title: String { self == .arrow ? "Стрілка" : self == .rect ? "Рамка" : "Олівець" }
        var symbol: String { self == .arrow ? "arrow.up.right" : self == .rect ? "square" : "pencil" }
    }

    static let colors: [NSColor] = [
        NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1),
        NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1),
        Brand.keyNS,
    ]
    /// Seconds a stroke stays fully visible before it fades.
    static let lifetime: TimeInterval = 4

    @Published var tool: Tool = .arrow
    @Published var colorIndex = 0
    @Published private(set) var active = false

    private var overlay: NSPanel?
    private var canvas: DrawCanvas?
    private var bar: NSPanel?

    /// `prepare` runs while the tool strip is on screen but still transparent: the recorder uses it to add the strip
    /// to the stream's excluded windows, so the strip itself never lands in the video.
    func start(on screen: NSScreen, above anchor: NSPanel?, prepare: @escaping () async -> Void = {}) {
        if overlay == nil { makeOverlay(on: screen) }
        active = true
        overlay?.ignoresMouseEvents = false
        overlay?.orderFrontRegardless()
        showBar(near: anchor, on: screen)
        bar?.alphaValue = 0
        let shown = bar
        Task { @MainActor in
            await prepare()
            shown?.alphaValue = 1
        }
        anchor?.orderFrontRegardless()
        NSCursor.crosshair.set()
    }

    /// Mouse goes back to the apps below; strokes already on screen keep fading.
    func pause() {
        active = false
        overlay?.ignoresMouseEvents = true
        bar?.orderOut(nil)
        bar = nil
        NSCursor.arrow.set()
    }

    func clear() { canvas?.clear() }

    func stop() {
        pause()
        canvas?.invalidate()
        overlay?.orderOut(nil)
        overlay = nil
        canvas = nil
    }

    private func makeOverlay(on screen: NSScreen) {
        let c = DrawCanvas(frame: CGRect(origin: .zero, size: screen.frame.size), model: self)
        let p = DrawPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // No Exclusion identifier on purpose: this window must be recorded.
        p.isReleasedWhenClosed = false
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = c
        p.setFrame(screen.frame, display: false)
        overlay = p
        canvas = c
    }

    private func showBar(near anchor: NSPanel?, on screen: NSScreen) {
        let host = NSHostingView(rootView: DrawBarView(model: self))
        let size = host.fittingSize
        let vis = screen.visibleFrame
        var origin = CGPoint(x: vis.midX - size.width / 2, y: vis.minY + 90)
        if let a = anchor?.frame {
            origin = CGPoint(x: a.midX - size.width / 2, y: a.maxY + 8)
            if origin.y + size.height > vis.maxY { origin.y = a.minY - size.height - 8 }
        }
        origin.x = min(max(origin.x, vis.minX + 8), vis.maxX - size.width - 8)
        let p = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.identifier = Exclusion.identifier   // the tool strip itself is not recorded
        p.isReleasedWhenClosed = false
        p.level = .screenSaver
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.appearance = NSAppearance(named: .darkAqua)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = host
        p.orderFrontRegardless()
        bar = p
    }
}

private final class DrawPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

private final class DrawCanvas: NSView {
    struct Stroke {
        var tool: RecordingDraw.Tool
        var color: NSColor
        var start: CGPoint
        var end: CGPoint
        var points: [CGPoint]
        var born = Date()
    }

    weak var model: RecordingDraw?
    private var strokes: [Stroke] = []
    private var current: Stroke?
    private var timer: Timer?

    init(frame: CGRect, model: RecordingDraw) {
        self.model = model
        super.init(frame: frame)
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func invalidate() { timer?.invalidate(); timer = nil }
    func clear() { strokes.removeAll(); current = nil; needsDisplay = true }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    private func tick() {
        let before = strokes.count
        strokes.removeAll { Date().timeIntervalSince($0.born) > RecordingDraw.lifetime + 0.6 }
        if !strokes.isEmpty || current != nil || before != strokes.count { needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        guard let m = model else { return }
        let p = convert(event.locationInWindow, from: nil)
        current = Stroke(tool: m.tool, color: RecordingDraw.colors[m.colorIndex], start: p, end: p, points: [p])
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard current != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        current?.end = p
        if current?.tool == .pen { current?.points.append(p) }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard var s = current else { return }
        current = nil
        s.born = Date()   // starts fading from the moment it is finished
        let moved = hypot(s.end.x - s.start.x, s.end.y - s.start.y)
        if moved > 3 || s.tool == .pen { strokes.append(s) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for s in strokes {
            let age = Date().timeIntervalSince(s.born)
            let fade = age <= RecordingDraw.lifetime ? 1 : max(0, 1 - (age - RecordingDraw.lifetime) / 0.6)
            render(s, alpha: CGFloat(fade))
        }
        if let c = current { render(c, alpha: 1) }
    }

    private func render(_ s: Stroke, alpha: CGFloat) {
        s.color.withAlphaComponent(alpha).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch s.tool {
        case .rect:
            path.appendRoundedRect(CGRect(p1: s.start, p2: s.end), xRadius: 6, yRadius: 6)
        case .pen:
            guard let f = s.points.first else { return }
            path.move(to: f)
            s.points.dropFirst().forEach { path.line(to: $0) }
        case .arrow:
            path.move(to: s.start); path.line(to: s.end)
            let ang = atan2(s.end.y - s.start.y, s.end.x - s.start.x)
            let head: CGFloat = 22
            for d in [CGFloat.pi * 0.84, -CGFloat.pi * 0.84] {
                path.move(to: s.end)
                path.line(to: CGPoint(x: s.end.x + head * cos(ang + d), y: s.end.y + head * sin(ang + d)))
            }
        }
        path.stroke()
    }
}

private struct DrawBarView: View {
    @ObservedObject var model: RecordingDraw

    var body: some View {
        HStack(spacing: 6) {
            ForEach(RecordingDraw.Tool.allCases) { t in
                Button { model.tool = t } label: {
                    HStack(spacing: 6) {
                        Image(systemName: t.symbol).font(.system(size: 12, weight: .medium))
                        Text(t.title).font(.system(size: 12.5, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .foregroundStyle(model.tool == t ? Brand.ink : Surface.text)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(model.tool == t ? Brand.key : Surface.button))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(model.tool == t ? Color.clear : Surface.border, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 6) {
                ForEach(Array(RecordingDraw.colors.enumerated()), id: \.offset) { i, c in
                    Button { model.colorIndex = i } label: {
                        Circle().fill(Color(nsColor: c)).frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.white.opacity(model.colorIndex == i ? 1 : 0.2), lineWidth: model.colorIndex == i ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .help("Колір")
                }
            }
            .padding(.horizontal, 6)
            Button { model.clear() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "eraser").font(.system(size: 12, weight: .medium))
                    Text("Стерти").font(.system(size: 12.5, weight: .medium))
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .foregroundStyle(Surface.text)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Surface.button))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Surface.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text("Зникає за \(Int(RecordingDraw.lifetime)) с").font(.system(size: 12)).foregroundStyle(Surface.muted).padding(.horizontal, 4)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Surface.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Surface.border, lineWidth: 1))
        .fixedSize()
    }
}
