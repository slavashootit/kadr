import AppKit
import SwiftUI

/// Small transient message at the top of the active screen.
@MainActor
enum HUD {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    /// `action` adds a button (e.g. "Повернути"); the HUD then takes clicks and stays a little longer.
    static func show(_ text: String, symbol: String = "checkmark.circle.fill", detail: String? = nil, seconds: Double = 1.8,
                     action: (title: String, run: () -> Void)? = nil) {
        hideWork?.cancel()
        panel?.orderOut(nil)

        let view = HUDView(text: text, symbol: symbol, detail: detail, action: action.map { a in
            (a.title, { a.run(); HUD.hideNow() })
        })
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let screen = NSScreen.withMouse
        let frame = CGRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 24,
                           width: size.width, height: size.height)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.identifier = Exclusion.identifier
        p.isReleasedWhenClosed = false
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.ignoresMouseEvents = action == nil
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = host
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        panel = p

        let work = DispatchWorkItem {
            Task { @MainActor in
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }) {
                    Task { @MainActor in p.orderOut(nil) }
                }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (action == nil ? seconds : max(seconds, 6)), execute: work)
    }

    static func hideNow() {
        hideWork?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    static func error(_ text: String, detail: String? = nil) { show(text, symbol: "exclamationmark.triangle.fill", detail: detail, seconds: 3.5) }

    /// Moves files to the Trash and offers "Повернути" for a few seconds.
    static func trashWithUndo(_ urls: [URL], then changed: @escaping () -> Void = {}) {
        var moved: [(from: URL, to: URL)] = []
        var layers: [(from: URL, to: URL)] = []   // the editable "….kadr" files that belong to trashed screenshots
        for u in urls {
            var result: NSURL?
            if (try? FileManager.default.trashItem(at: u, resultingItemURL: &result)) != nil, let r = result as URL? {
                moved.append((u, r))
                if let p = EditorProject.existing(for: u) {
                    var pr: NSURL?
                    if (try? FileManager.default.trashItem(at: p, resultingItemURL: &pr)) != nil, let r2 = pr as URL? { layers.append((p, r2)) }
                }
            }
        }
        guard !moved.isEmpty else { HUD.error("Не вдалося перенести в кошик"); return }
        NotificationCenter.default.post(name: .kadrHistoryChanged, object: nil)
        changed()
        HUD.show(moved.count == 1 ? "У кошику" : "У кошику: \(moved.count)", symbol: "trash", detail: moved.count == 1 ? moved[0].from.lastPathComponent : nil,
                 action: ("Повернути", {
                     for m in moved + layers { try? FileManager.default.moveItem(at: m.to, to: m.from) }
                     NotificationCenter.default.post(name: .kadrHistoryChanged, object: nil)
                     changed()
                     HUD.show("Повернуто", symbol: "arrow.uturn.backward")
                 }))
    }
}

private struct HUDView: View {
    let text: String
    let symbol: String
    let detail: String?
    var action: (title: String, run: () -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 3) {
                Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).lineLimit(3).frame(maxWidth: 360, alignment: .leading)
                }
            }
            if let action {
                Button(action.title) { action.run() }
                    .buttonStyle(.brandProminent)
                    .controlSize(.small)
                    .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.5))
        .environment(\.colorScheme, .dark)
    }
}

/// Big countdown in the middle of the screen (self-timer, recording start).
@MainActor
enum Countdown {
    /// Returns false when `isCancelled` turned true before the end (the panel is gone either way).
    @discardableResult
    static func run(seconds: Int, on screen: NSScreen = .withMouse, isCancelled: @escaping () -> Bool = { false }) async -> Bool {
        guard seconds > 0 else { return !isCancelled() }
        let size = CGSize(width: 160, height: 160)
        let p = NSPanel(contentRect: CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2,
                                            width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.identifier = Exclusion.identifier
        p.level = .screenSaver
        p.backgroundColor = .clear
        p.isOpaque = false
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        for n in stride(from: seconds, through: 1, by: -1) {
            p.contentView = NSHostingView(rootView:
                Text("\(n)").font(.system(size: 84, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    .frame(width: size.width, height: size.height)
                    .background(Circle().fill(Color.black.opacity(0.7))))
            p.orderFrontRegardless()
            for _ in 0..<10 {
                if isCancelled() { p.orderOut(nil); return false }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        p.orderOut(nil)
        try? await Task.sleep(nanoseconds: 120_000_000)  // let the window server drop the panel
        return !isCancelled()
    }
}
