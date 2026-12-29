import Carbon.HIToolbox
import os

/// Keys the system hands to us instead of the app in front. This needs no
/// permission, and other typing never comes through here.
final class HotKeys {
    private static let signature: OSType = 0x4861_726B // "Hark"

    private let onEvent: (HotKey, _ isDown: Bool) -> Void
    private var registered: [HotKey: (id: UInt32, ref: EventHotKeyRef)] = [:]
    private var lastID: UInt32 = 0
    private var handler: EventHandlerRef?

    init(onEvent: @escaping (HotKey, _ isDown: Bool) -> Void) { self.onEvent = onEvent }

    isolated deinit {
        for (_, ref) in registered.values { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }

    /// Watches for exactly these, and returns those the system refused.
    @discardableResult
    func watch(_ wanted: Set<HotKey>, on layout: KeyboardLayout) -> Set<HotKey> {
        for (key, entry) in registered where !wanted.contains(key) {
            UnregisterEventHotKey(entry.ref)
            registered[key] = nil
        }
        var refused: Set<HotKey> = []
        for key in wanted where registered[key] == nil {
            installHandler()
            lastID += 1
            var ref: EventHotKeyRef?
            let modifiers = key.modifiers.reduce(0) { $0 | $1.carbon }
            let status = layout.code(for: key.key).map {
                RegisterEventHotKey(UInt32($0), UInt32(modifiers), EventHotKeyID(signature: Self.signature, id: lastID),
                                    GetEventDispatcherTarget(), 0, &ref)
            }
            if let ref {
                registered[key] = (lastID, ref)
            } else {
                refused.insert(key)
                Logger(subsystem: "tw.nath.hark", category: "hotkeys")
                    .error("Can't register \(key.key.name, privacy: .public): \(status ?? 0)")
            }
        }
        return refused
    }

    private func installHandler() {
        guard handler == nil else { return }
        let specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard let me, id.signature == HotKeys.signature else { return OSStatus(eventNotHandledErr) }
            let hotKeys = Unmanaged<HotKeys>.fromOpaque(me).takeUnretainedValue()
            let (number, isDown) = (id.id, GetEventKind(event) == UInt32(kEventHotKeyPressed))
            MainActor.assumeIsolated { hotKeys.handle(number, isDown) }
            return noErr
        }, specs.count, specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func handle(_ id: UInt32, _ isDown: Bool) {
        guard let key = registered.first(where: { $0.value.id == id })?.key else { return }
        onEvent(key, isDown)
    }
}
