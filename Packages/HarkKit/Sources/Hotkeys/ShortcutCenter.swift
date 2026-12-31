import Carbon.HIToolbox
import Foundation

/// Watches for the shortcuts and says when one is used.
public final class ShortcutCenter: NSObject {
    public nonisolated enum Phase: Sendable {
        case pressed
        /// For shortcuts with `hold`. Every `holdBegan` is followed by one
        /// `holdEnded`, also when the shortcuts change in between.
        case holdBegan, holdEnded
    }

    public var onTrigger: (Shortcut, Phase) -> Void = { _, _ in }
    /// Modifiers went down that may turn out to be a shortcut once they're let
    /// go of, or not to be one after all. After `onTrigger` if they were.
    public var onPromise: (Bool) -> Void = { _ in }
    private var isPromised = false
    private let watch = OneShot()
    /// How soon another key takes the promise back. The tap doesn't see other
    /// keys, only how many there were, and only while modifiers are down.
    private static let glance: TimeInterval = 0.02
    /// The longest time between two presses of a double press.
    public var multiTapInterval: TimeInterval = 0.25 { didSet { machine.timing.multiTap = multiTapInterval } }
    /// How long keys must stay down to count as held.
    public var holdDelay: TimeInterval = 0.25 { didSet { machine.timing.hold = holdDelay } }
    /// What `set` last returned, updated when the keyboard layout changes.
    public private(set) var problems: [ShortcutProblem] = []

    private var shortcuts: [Shortcut] = []
    /// The ones in use, in the order the machine knows them.
    private var used: [Shortcut] = []
    private var machine = GestureMachine([])
    private var layout = KeyboardLayout.current()
    private var isSuspended = false
    private var tap: ModifierTap?
    private let timer = OneShot()
    private lazy var hotKeys = HotKeys { [weak self] key, isDown in self?.hotKey(key, isDown) }

    public override init() {
        super.init()
        // An app that is never in front only gets these if it says so.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(layoutChanged), name: .init(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately)
    }

    isolated deinit { DistributedNotificationCenter.default().removeObserver(self) }

    /// Replaces all shortcuts. Those with a problem that isn't an advisory
    /// don't work; the rest do. Call it again after getting permission.
    @discardableResult
    public func set(_ shortcuts: [Shortcut]) -> [ShortcutProblem] {
        restart { self.shortcuts = shortcuts }
        return problems
    }

    /// Lets every key through, so that a new shortcut can be recorded.
    public func suspend() { restart { isSuspended = true } }
    public func resume() { restart { isSuspended = false } }

    // MARK: Permission

    public var hasInputMonitoring: Bool { CGPreflightListenEventAccess() }

    /// Asks for the permission that modifiers on their own need. Nothing else
    /// here ever asks. Returns whether it is granted already.
    @discardableResult
    public func requestInputMonitoring() -> Bool { CGRequestListenEventAccess() }

    // MARK: Watching

    private func restart(_ change: () -> Void) {
        let ended = machine.reset().map { (used[$0.entry], $0.phase) }
        timer.cancel()
        tap = nil
        hotKeys.watch([], on: layout)
        change()
        start()
        for (shortcut, phase) in ended { onTrigger(shortcut, phase) }
        promise()
    }

    private func start() {
        var canListen = hasInputMonitoring
        var plan = makePlan(canListen)
        if !isSuspended, plan.usable.contains(where: \.sequence.needsInputMonitoring) {
            tap = ModifierTap { [weak self] in self?.modifiers($0, isKnown: $1) }
            if tap == nil {
                canListen = false
                plan = makePlan(canListen)
            }
        }
        used = plan.usable.map { shortcuts[$0.index] }
        problems = plan.problems
        machine = GestureMachine(
            plan.usable.map { .init(steps: $0.sequence.steps, hold: shortcuts[$0.index].hold == true) },
            timing: .init(multiTap: multiTapInterval, hold: holdDelay))
        guard !isSuspended else { return }
        for key in hotKeys.watch(machine.armed, on: layout) {
            let affected = plan.usable.filter { $0.sequence.steps[0].hotKey == key }
            let names = affected.map { "「\($0.sequence.display)」" }.joined(separator: "、")
            problems.append(ShortcutProblem(.registrationFailed, affected.map(\.index), in: shortcuts, "系統不讓 Hark 使用\(names)，請換一組按鍵。"))
        }
    }

    private func makePlan(_ canListen: Bool) -> ShortcutPlan {
        ShortcutPlan(shortcuts, canListen: canListen) { layout.code(for: $0) != nil }
    }

    @objc private func layoutChanged() {
        let new = KeyboardLayout.current()
        // Switching between input methods mostly keeps the letters in place.
        if new != layout { restart { layout = new } }
    }

    // MARK: Events

    private func hotKey(_ key: HotKey, _ isDown: Bool) {
        // The system doesn't say which ⌥ it was, but the keyboard knows.
        run(isDown ? machine.pressed(key, held: HeldModifiers.now().down, at: now) : machine.released(key, at: now))
    }

    private func modifiers(_ held: Set<Modifier>, isKnown: Bool) {
        if !isKnown { machine.spoil() }
        run(machine.modifiers(held, at: now))
    }

    private func run(_ triggers: [GestureMachine.Trigger]) {
        hotKeys.watch(machine.armed, on: layout)
        if let deadline = machine.deadline {
            timer.set(at: deadline) { [weak self] in
                guard let self else { return }
                self.run(self.machine.advance(to: self.now))
            }
        } else {
            timer.cancel()
        }
        // Last, because it may well call `set` or `suspend`.
        for (shortcut, phase) in triggers.map({ (used[$0.entry], $0.phase) }) { onTrigger(shortcut, phase) }
        promise()
    }

    private func promise() {
        let isOn = !machine.promised(at: now).isEmpty
        if isOn {
            watch.set(at: OneShot.now + Self.glance) { [weak self] in self?.promise() }
        } else {
            watch.cancel()
        }
        guard isOn != isPromised else { return }
        isPromised = isOn
        onPromise(isOn)
    }

    private var now: GestureMachine.Moment {
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        return .init(time: OneShot.now, activity: types.reduce(0) {
            $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1)
        })
    }
}
