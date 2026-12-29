import AppKit

/// Works out a shortcut from the keys pressed in a settings screen. Feed it
/// every keyDown, keyUp and flagsChanged after `ShortcutCenter.suspend()`, and
/// keep them from going anywhere else. Take them from a local event monitor:
/// views never see the keyUp of a ⌘ combination.
public final class ShortcutRecorder {
    public struct Recording: Equatable, Sendable {
        public var sequence: KeySequence
        /// The last keys were held down rather than pressed.
        public var hold: Bool
    }

    /// What there is so far, after each step.
    public var onChange: (Recording) -> Void = { _ in }
    /// A hold ended, no further step came, or the keys can't be used. After
    /// this it is ready to record again.
    public var onFinish: (Result<Recording, KeySequence.ParseError>) -> Void = { _ in }
    /// Same as in the center, so that a double press recorded here is quick
    /// enough to work there.
    public var multiTapInterval: TimeInterval = 0.25

    /// Longer than the real one: people press slowly when they try things.
    private static let holdTime: TimeInterval = 0.5
    private static let patience: TimeInterval = 1

    private var steps: [KeyStep] = []
    private var lastStep: TimeInterval = 0
    private var modifiers = HeldModifiers()
    /// Modifiers going down and up with nothing else pressed.
    private var tap: (peak: Set<Modifier>, began: TimeInterval)?
    private var key: (code: UInt16, began: TimeInterval)?
    private let layout: KeyboardLayout
    private let timer = OneShot()

    public convenience init() { self.init(layout: .current()) }
    init(layout: KeyboardLayout) { self.layout = layout }

    public func handle(_ event: NSEvent) {
        let now = event.timestamp
        switch event.type {
        case .keyDown:
            guard !event.isARepeat else { return }
            tap = nil
            guard let pressed = layout.key(for: Int(event.keyCode)) else { return fail(.unsupportedKey) }
            // Not the fn flag: arrows and F-keys always have it.
            var kinds = modifiers.down.filter { $0.kind == .fn }
            for kind in Modifier.Kind.allCases where kind != .fn && event.flags.contains(kind.flag) { kinds.insert(Modifier(kind)) }
            key = (event.keyCode, now)
            add(KeyStep(kinds, pressed), began: now, ended: now)
        case .keyUp:
            guard let key, key.code == event.keyCode else { return }
            self.key = nil
            if now - key.began >= Self.holdTime { return finish(hold: true) }
        case .flagsChanged:
            changeModifiers(event, at: now)
        default:
            return
        }
        if !steps.isEmpty, key == nil, modifiers.down.isEmpty {
            timer.set(at: now + Self.patience) { [weak self] in self?.finish(hold: false) }
        } else {
            timer.cancel()
        }
    }

    public func reset() {
        steps = []
        modifiers = HeldModifiers()
        tap = nil
        key = nil
        timer.cancel()
    }

    private func changeModifiers(_ event: NSEvent, at now: TimeInterval) {
        let wereDown = !modifiers.down.isEmpty
        guard modifiers.change(code: Int(event.keyCode), flags: event.flags) else { tap = nil; return }
        if !modifiers.down.isEmpty {
            if wereDown { tap?.peak.formUnion(modifiers.down) } else { tap = (modifiers.down, now) }
        } else if let done = tap {
            tap = nil
            // The left ones are what everybody uses, so they mean either
            // side. Reaching for a right one is on purpose.
            let names = done.peak.map { Modifier($0.kind, $0.side == .right ? .right : nil) }
            let hold = now - done.began >= Self.holdTime
            add(KeyStep(Set(names), nil), began: done.began, ended: now, hold: hold)
            if hold { finish(hold: true) }
        }
    }

    private func add(_ step: KeyStep, began: TimeInterval, ended: TimeInterval, hold: Bool = false) {
        // Too slow for a double press, so it must be another try.
        if began - lastStep > multiTapInterval, steps.allSatisfy({ $0 == step }) { steps = [] }
        steps.append(step)
        lastStep = ended
        do throws(KeySequence.ParseError) {
            onChange(Recording(sequence: try KeySequence(steps: steps), hold: hold))
        } catch {
            fail(error)
        }
    }

    /// Also called by the timer.
    func finish(hold: Bool) {
        guard let sequence = try? KeySequence(steps: steps) else { return }
        reset()
        onFinish(.success(Recording(sequence: sequence, hold: hold)))
    }

    private func fail(_ error: KeySequence.ParseError) {
        reset()
        onFinish(.failure(error))
    }
}

private extension NSEvent {
    /// The same bits under another name.
    var flags: CGEventFlags { CGEventFlags(rawValue: UInt64(modifierFlags.rawValue)) }
}
