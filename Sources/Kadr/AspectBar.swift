import AppKit
import SwiftUI

/// Frame proportions while choosing an area. Persisted so the last choice sticks.
enum FrameAspect: String, CaseIterable, Identifiable {
    case free, wide, square, portrait, tall
    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: return "Вільна"
        case .wide: return "16:9"
        case .square: return "1:1"
        case .portrait: return "4:5"
        case .tall: return "9:16"
        }
    }

    /// width / height, nil = free.
    var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .wide: return 16.0 / 9
        case .square: return 1
        case .portrait: return 4.0 / 5
        case .tall: return 9.0 / 16
        }
    }

    static let key = "selectionAspect"
    static var saved: FrameAspect {
        get { FrameAspect(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .free }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

@MainActor
final class AspectState: ObservableObject {
    @Published var aspect: FrameAspect = .saved {
        didSet { FrameAspect.saved = aspect; onChange?() }
    }
    var onChange: (() -> Void)?

    func cycle() {
        let all = FrameAspect.allCases
        aspect = all[(all.firstIndex(of: aspect)! + 1) % all.count]
    }
}

/// Small bar under the menu bar while an area is being chosen. A non-activating panel, so the overlay keeps the keyboard.
@MainActor
final class AspectBar {
    private var panel: NSPanel?

    func show(on screen: NSScreen, state: AspectState) {
        let host = NSHostingView(rootView: AspectBarView(state: state))
        let fit = host.fittingSize
        let menuBar = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        let origin = CGPoint(x: screen.frame.midX - fit.width / 2, y: screen.frame.maxY - menuBar - fit.height - 56)
        let p = NSPanel(contentRect: CGRect(origin: origin, size: fit), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.identifier = Exclusion.identifier
        p.isReleasedWhenClosed = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.appearance = NSAppearance(named: .darkAqua)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = host
        p.orderFrontRegardless()
        panel = p
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct AspectBarView: View {
    @ObservedObject var state: AspectState

    var body: some View {
        HStack(spacing: 6) {
            ForEach(FrameAspect.allCases) { a in
                Button { state.aspect = a } label: {
                    Text(a.title).font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .foregroundStyle(state.aspect == a ? Brand.ink : Surface.text)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.aspect == a ? Brand.key : Surface.button))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(state.aspect == a ? Color.clear : Surface.border, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("R — наступна · стрілки рухають рамку, ⇧ крок 10, ⌥ міняють розмір")
                .font(.system(size: 12)).foregroundStyle(Surface.muted).padding(.horizontal, 6)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Surface.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Surface.border, lineWidth: 1))
        .fixedSize()
    }
}
