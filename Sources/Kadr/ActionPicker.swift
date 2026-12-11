import AppKit
import SwiftUI

/// "One key" mode: a single hotkey opens this strip near the pointer, and a digit (or a click) picks the capture.
@MainActor
enum ActionPicker {
    struct Choice: Identifiable {
        let action: HotKeyAction
        let title: String
        let symbol: String
        var id: String { action.rawValue }
    }

    static let choices: [Choice] = [
        Choice(action: .area, title: "Область", symbol: "crop"),
        Choice(action: .window, title: "Вікно", symbol: "macwindow"),
        Choice(action: .fullscreen, title: "Екран", symbol: "display"),
        Choice(action: .recordVideo, title: "Запис", symbol: "video"),
        Choice(action: .ocr, title: "Текст (OCR)", symbol: "text.viewfinder"),
        Choice(action: .scrolling, title: "Скролінг", symbol: "arrow.down.doc"),
    ]

    private static var panel: PickerPanel?
    private static var monitor: Any?

    static var isOpen: Bool { panel != nil }

    static func show(_ pick: @escaping (HotKeyAction) -> Void) {
        if isOpen { close(); return }   // pressing the hotkey again dismisses it
        let view = PickerView(choices: choices) { a in
            close()
            // Let the panel disappear before an overlay freezes the screen.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000)
                pick(a)
            }
        }
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let screen = NSScreen.withMouse
        let m = NSEvent.mouseLocation
        let vis = screen.visibleFrame
        var origin = CGPoint(x: m.x - size.width / 2, y: m.y - size.height - 24)
        if origin.y < vis.minY + 8 { origin.y = m.y + 24 }
        origin.x = min(max(origin.x, vis.minX + 8), vis.maxX - size.width - 8)
        origin.y = min(max(origin.y, vis.minY + 8), vis.maxY - size.height - 8)

        let p = PickerPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        p.identifier = Exclusion.identifier
        p.isReleasedWhenClosed = false
        p.level = .screenSaver
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.appearance = NSAppearance(named: .darkAqua)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = host
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { close(); return nil }
            if let ch = e.charactersIgnoringModifiers, let n = Int(ch), (1...choices.count).contains(n) {
                let a = choices[n - 1].action
                close()
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    pick(a)
                }
                return nil
            }
            return e
        }
        // Clicking anywhere else closes it.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { _ in
            MainActor.assumeIsolated { close() }
        }
    }

    static func close() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct PickerView: View {
    let choices: [ActionPicker.Choice]
    let pick: (HotKeyAction) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                Button { pick(c.action) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: c.symbol).font(.system(size: 13, weight: .medium)).frame(width: 16)
                        Text(c.title).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
                        Text("\(i + 1)").font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(i == 0 ? Brand.ink.opacity(0.66) : Surface.muted)
                            .padding(.leading, 2)
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 36)
                    .foregroundStyle(i == 0 ? Brand.ink : Surface.text)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(i == 0 ? Brand.key : Surface.button))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(i == 0 ? Color.clear : Surface.border, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("Esc — закрити").font(.system(size: 12)).foregroundStyle(Surface.muted).padding(.horizontal, 6)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Surface.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Surface.border, lineWidth: 1))
        .fixedSize()
    }
}
