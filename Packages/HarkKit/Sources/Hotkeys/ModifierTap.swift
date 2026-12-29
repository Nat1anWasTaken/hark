import CoreGraphics
import Foundation

/// Watches ⌘, ⌥, ⌃, ⇧ and fn, and no other key. Needs Input Monitoring, and
/// can only look: what is pressed still reaches the app in front.
final class ModifierTap {
    /// `isKnown` is false if some other key changed, such as Caps Lock, or if
    /// events went missing.
    private let onChange: (_ held: Set<Modifier>, _ isKnown: Bool) -> Void
    private var held = HeldModifiers.now()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    /// Nil without the permission.
    init?(onChange: @escaping (_ held: Set<Modifier>, _ isKnown: Bool) -> Void) {
        self.onChange = onChange
        // Creating the tap without permission could make the system ask.
        guard CGPreflightListenEventAccess() else { return nil }
        port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: 1 << CGEventType.flagsChanged.rawValue,
            callback: { _, type, event, me in
                if let me {
                    let tap = Unmanaged<ModifierTap>.fromOpaque(me).takeUnretainedValue()
                    let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
                    let flags = event.flags
                    MainActor.assumeIsolated { tap.handle(type, code, flags) }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        guard let port else { return nil }
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    isolated deinit {
        guard let port else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(port)
    }

    private func handle(_ type: CGEventType, _ code: Int, _ flags: CGEventFlags) {
        if type == .flagsChanged {
            let isKnown = held.change(code: code, flags: flags)
            onChange(held.down, isKnown)
        } else if let port {
            // The system turns a tap off if it was slow to answer once.
            CGEvent.tapEnable(tap: port, enable: true)
            held = .now()
            onChange(held.down, false)
        }
    }
}
