import Carbon.HIToolbox
import CoreGraphics

nonisolated struct Modifier: Hashable, Sendable {
    /// In the order menus show them.
    enum Kind: String, Sendable, CaseIterable { case fn, ctrl, option, shift, cmd }
    enum Side: String, Sendable { case left, right }

    var kind: Kind
    /// Nil means either side will do.
    var side: Side?

    init(_ kind: Kind, _ side: Side? = nil) {
        self.kind = kind
        self.side = side
    }

    init?(named text: String) {
        var text = text
        for side in [Side.left, .right] where text.hasPrefix(side.rawValue + "_") {
            self.side = side
            text.removeFirst(side.rawValue.count + 1)
        }
        guard let kind = Modifier.aliases[text] ?? Kind(rawValue: text), kind != .fn || side == nil else { return nil }
        self.kind = kind
    }

    var name: String { (side.map { $0.rawValue + "_" } ?? "") + kind.rawValue }

    var symbol: String {
        let symbol = switch kind {
        case .fn: "fn"
        case .ctrl: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .cmd: "⌘"
        }
        return switch side {
        case nil: symbol
        case .left: "左" + symbol
        case .right: "右" + symbol
        }
    }

    func overlaps(_ other: Modifier) -> Bool {
        kind == other.kind && (side == nil || other.side == nil || side == other.side)
    }

    private static let aliases: [String: Kind] = [
        "command": .cmd, "⌘": .cmd, "alt": .option, "opt": .option, "⌥": .option,
        "control": .ctrl, "⌃": .ctrl, "⇧": .shift, "function": .fn, "globe": .fn,
    ]
}

/// Follows which modifiers are down, left and right apart.
nonisolated struct HeldModifiers {
    private(set) var down: Set<Modifier> = []

    private static let keys: [Int: Modifier] = [
        kVK_Command: Modifier(.cmd, .left), kVK_RightCommand: Modifier(.cmd, .right),
        kVK_Option: Modifier(.option, .left), kVK_RightOption: Modifier(.option, .right),
        kVK_Control: Modifier(.ctrl, .left), kVK_RightControl: Modifier(.ctrl, .right),
        kVK_Shift: Modifier(.shift, .left), kVK_RightShift: Modifier(.shift, .right),
        kVK_Function: Modifier(.fn),
    ]

    /// False for keys that aren't tracked, such as Caps Lock.
    mutating func change(code: Int, flags: CGEventFlags) -> Bool {
        // The flags only say that some ⌘ is down. If they still do after a
        // key that was down changed, the other one is holding it.
        down = down.filter { flags.contains($0.kind.flag) }
        guard let key = Self.keys[code] else { return false }
        if flags.contains(key.kind.flag), !down.contains(key) { down.insert(key) } else { down.remove(key) }
        return true
    }

    /// Asks the system, for when no event told us.
    static func now() -> HeldModifiers {
        var held = HeldModifiers()
        for (code, modifier) in keys where CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(code)) {
            held.down.insert(modifier)
        }
        return held
    }
}

nonisolated extension Modifier.Kind {
    var flag: CGEventFlags {
        switch self {
        case .fn: .maskSecondaryFn
        case .ctrl: .maskControl
        case .option: .maskAlternate
        case .shift: .maskShift
        case .cmd: .maskCommand
        }
    }

    /// Carbon.h doesn't say so, but hot keys take the fn bit too, and only
    /// fire when fn is down as asked.
    var carbon: Int {
        switch self {
        case .fn: kEventKeyModifierFnMask
        case .ctrl: controlKey
        case .option: optionKey
        case .shift: shiftKey
        case .cmd: cmdKey
        }
    }
}
