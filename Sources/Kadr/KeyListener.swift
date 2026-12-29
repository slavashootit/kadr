import AppKit

/// Overhears key presses for the keystrokes shown in a recording. It only listens, so Input Monitoring is enough:
/// the wider permission to control other apps (System & App Protection Override since macOS 27.3) is not needed.
@MainActor
final class KeyListener {
    /// People who allowed Kadr in Accessibility before keep it: that permission covers listening too.
    static var isAllowed: Bool { CGPreflightListenEventAccess() || AXIsProcessTrusted() }

    static func openSettings() {
        CGRequestListenEventAccess()    // puts Kadr into the list (not on macOS 27.3: people add it with “+”)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let onKey: (NSEvent) -> Void

    /// nil when macOS does not let Kadr listen.
    init?(_ onKey: @escaping (NSEvent) -> Void) {
        self.onKey = onKey
        guard Self.isAllowed else { return nil }
        let callback: CGEventTapCallBack = { _, type, event, info in
            let me = Unmanaged<KeyListener>.fromOpaque(info!).takeUnretainedValue()
            MainActor.assumeIsolated { me.heard(type, event) }   // the tap runs on the main run loop
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue), callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func heard(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown:
            // Keys typed into Kadr's own windows are not part of the recording.
            if !NSApp.isActive, let key = NSEvent(cgEvent: event) { onKey(key) }
        default: break
        }
    }

    /// Must be called before letting go of the listener: the tap keeps an unretained pointer to it.
    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }
}
