import AppKit
import KadrLogic
import ScreenCaptureKit
import SwiftUI

/// Scrolling capture: the user scrolls the selected area, frames are stitched by matching overlapping rows.
@MainActor
final class ScrollCapture: ObservableObject {
    static let shared = ScrollCapture()

    @Published private(set) var running = false
    @Published private(set) var heightPx = 0
    /// Set when frames stop matching (scrolled too fast or upwards); cleared by the next match.
    @Published private(set) var stuck = false
    private var misses = 0
    private var escKey: UInt32?
    private var strips: [CGImage] = []
    private var lastSig: RowSignature?
    private var loop: Task<Void, Never>?
    private var filter: SCContentFilter?
    private var config: SCStreamConfiguration?
    private var scale: CGFloat = 2
    private var chrome: [NSWindow] = []
    private let maxHeight = 40_000

    func start() async {
        guard !running else { finish(); return }
        guard let sel = await SelectionController.run(mode: .area, allowWindowMode: true, hint: "Скролінг-знімок") else { return }
        let (screen, r) = sel.screenAndRect
        let rect = r.integral
        guard rect.width >= 40, rect.height >= 80 else { HUD.error("Область замала для скролінгу"); return }

        showChrome(rect: rect, on: screen)
        do {
            let content = try await Capture.content()
            guard let display = Capture.display(for: screen, in: content) else { throw KadrError.noDisplay }
            filter = SCContentFilter(display: display, excludingWindows: Capture.excludedWindows(in: content))
            let cfg = SCStreamConfiguration()
            scale = screen.backingScaleFactor
            cfg.sourceRect = rect
            cfg.width = Int(rect.width * scale)
            cfg.height = Int(rect.height * scale)
            cfg.showsCursor = false
            cfg.captureResolution = .best
            cfg.colorSpaceName = CGColorSpace.sRGB
            config = cfg
        } catch {
            tearDown()
            Capture.report(error)
            return
        }

        strips = []
        lastSig = nil
        heightPx = 0
        misses = 0
        stuck = false
        running = true
        escKey = HotKeyCenter.shared.registerTemporary(keyCode: 53) { [weak self] in
            self?.cancel()
            HUD.show("Скролінг-знімок скасовано", symbol: "xmark.circle")
        }
        loop = Task { [weak self] in
            while let self, self.running {
                await self.tick()
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
        }
    }

    private func tick() async {
        guard let filter, let config,
              let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return }
        let sig = await Task.detached(priority: .userInitiated) { RowSignature(img) }.value
        guard let sig else { return }
        guard let last = lastSig else {
            strips = [img]
            lastSig = sig
            heightPx = img.height
            return
        }
        let dy = await Task.detached(priority: .userInitiated) { RowSignature.offset(from: last, to: sig) }.value
        if dy == 0 { return }   // nothing moved
        guard let dy, dy > 0 else {
            // No match: the page jumped too far between frames, or went up. Keep the last good frame and say so.
            misses += 1
            if misses >= 3, !stuck { stuck = true }
            return
        }
        misses = 0
        if stuck { stuck = false }
        if let strip = img.cropping(to: CGRect(x: 0, y: img.height - dy, width: img.width, height: dy)) {
            strips.append(strip)
            heightPx += dy
        }
        lastSig = sig
        if heightPx >= maxHeight { finish() }
    }

    func finish() {
        guard running else { return }
        running = false
        loop?.cancel()
        loop = nil
        tearDown()
        guard let image = compose() else { HUD.error("Нічого не знято"); return }
        AppCoordinator.shared.deliver(image: image, scale: scale, screenRect: nil)
    }

    func cancel() {
        running = false
        loop?.cancel()
        loop = nil
        strips = []
        tearDown()
    }

    private func compose() -> CGImage? {
        guard let first = strips.first else { return nil }
        let w = first.width
        let h = strips.reduce(0) { $0 + $1.height }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var y = h
        for s in strips {
            y -= s.height
            ctx.draw(s, in: CGRect(x: 0, y: y, width: w, height: s.height))
        }
        return ctx.makeImage()
    }

    private func showChrome(rect: CGRect, on screen: NSScreen) {
        let g = screen.globalRect(fromTopLeft: rect)
        let border = NSWindow(contentRect: g.insetBy(dx: -3, dy: -3), styleMask: .borderless, backing: .buffered, defer: false)
        border.identifier = Exclusion.identifier
        border.isReleasedWhenClosed = false
        border.level = .screenSaver
        border.backgroundColor = .clear
        border.isOpaque = false
        border.ignoresMouseEvents = true
        border.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let bv = NSView(frame: CGRect(origin: .zero, size: border.frame.size))
        bv.wantsLayer = true
        bv.layer?.borderColor = NSColor.systemBlue.cgColor
        bv.layer?.borderWidth = 2.5
        bv.layer?.cornerRadius = 3
        border.contentView = bv
        border.orderFrontRegardless()
        chrome.append(border)

        let size = CGSize(width: 400, height: 48)
        var origin = CGPoint(x: g.midX - size.width / 2, y: g.maxY + 10)
        if origin.y + size.height > screen.visibleFrame.maxY { origin.y = g.minY - size.height - 10 }
        if origin.y < screen.visibleFrame.minY { origin = CGPoint(x: g.midX - size.width / 2, y: g.maxY - size.height - 10) }
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = Exclusion.identifier
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: ScrollControls(capture: self))
        panel.orderFrontRegardless()
        chrome.append(panel)
    }

    private func tearDown() {
        HotKeyCenter.shared.unregisterTemporary(escKey)
        escKey = nil
        chrome.forEach { $0.orderOut(nil) }
        chrome.removeAll()
        filter = nil
        config = nil
        lastSig = nil
    }
}

private struct ScrollControls: View {
    @ObservedObject var capture: ScrollCapture

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.doc").foregroundStyle(.white)
            Text(capture.stuck ? "Не зшивається — повернись трохи вгору й скроль повільніше"
                 : capture.heightPx == 0 ? "Скроль повільно вниз · Esc — скасувати" : "\(capture.heightPx) px · Esc — скасувати")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(capture.stuck ? Color.orange : Color.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Готово") { capture.finish() }
                .buttonStyle(.borderedProminent).controlSize(.small)
            Button { capture.cancel() } label: { Image(systemName: "xmark").foregroundStyle(.white.opacity(0.8)) }
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(width: 400, height: 48)
        .background(Capsule().fill(Color.black.opacity(0.85)))
    }
}
