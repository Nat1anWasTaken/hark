import Foundation

/// Keys pressed together: maybe some modifiers, and at most one other key.
nonisolated struct KeyStep: Hashable, Sendable {
    let modifiers: Set<Modifier>
    /// Nil for modifiers on their own.
    let key: Key?

    init(_ modifiers: Set<Modifier>, _ key: Key?) {
        if let other = key?.withFn, modifiers.contains(Modifier(.fn)) {
            self.modifiers = modifiers.subtracting([Modifier(.fn)])
            self.key = other
        } else {
            self.modifiers = modifiers
            self.key = key
        }
    }

    /// Nil when the system can't watch for this step as a hot key.
    var hotKey: HotKey? { key.map { HotKey(key: $0, modifiers: Set(modifiers.map(\.kind))) } }

    /// One press could mean either.
    func overlaps(_ other: KeyStep) -> Bool {
        key == other.key && modifiers.count == other.modifiers.count
            && modifiers.allSatisfy { m in other.modifiers.contains { $0.overlaps(m) } }
    }

    func matches(_ hotKey: HotKey, held: Set<Modifier>) -> Bool {
        self.hotKey == hotKey && modifiers.allSatisfy { $0.side == nil || held.contains($0) }
    }

    /// `held` is part of this step, or all of it.
    func covers(_ held: Set<Modifier>) -> Bool {
        key == nil && held.count <= modifiers.count
            && held.allSatisfy { h in modifiers.contains { $0.overlaps(h) } }
    }

    func matches(modifiers held: Set<Modifier>) -> Bool { held.count == modifiers.count && covers(held) }

    private var sorted: [Modifier] {
        Modifier.Kind.allCases.flatMap { kind in modifiers.filter { $0.kind == kind } }
    }

    var description: String { (sorted.map(\.name) + (key.map { [$0.name] } ?? [])).joined(separator: "+") }

    var display: String {
        let text = sorted.map(\.symbol).joined() + (key?.symbol ?? "")
        // "fnSpace" would read as one word.
        return text.hasPrefix("fn") && text != "fn" ? "fn+" + text.dropFirst(2) : text
    }
}

/// What the system can watch for. It can't tell left from right.
nonisolated struct HotKey: Hashable, Sendable {
    var key: Key
    var modifiers: Set<Modifier.Kind>
}

/// `+` joins keys pressed together, a space separates steps done one after
/// another: "option+space", "cmd cmd", "ctrl+k c".
public nonisolated struct KeySequence: Hashable, Sendable, CustomStringConvertible {
    let steps: [KeyStep]

    public init(parsing text: String) throws(ParseError) {
        var steps: [KeyStep] = []
        for word in text.lowercased().split(whereSeparator: \.isWhitespace) {
            steps.append(try Self.step(String(word)))
        }
        try self.init(steps: steps)
    }

    init(steps: [KeyStep]) throws(ParseError) {
        guard let first = steps.first else { throw .empty }
        if let key = first.key, !key.isFunctionKey, first.modifiers.allSatisfy({ $0.kind == .shift }) {
            throw .blocksKey(first.display)
        }
        self.steps = steps
    }

    private static func step(_ word: String) throws(ParseError) -> KeyStep {
        var modifiers: Set<Modifier> = []
        var key: Key?
        for part in word.split(separator: "+", omittingEmptySubsequences: false) {
            if part.isEmpty { throw .missingKey(word) }
            if let modifier = Modifier(named: String(part)) {
                if modifiers.contains(where: { $0.kind == modifier.kind }) { throw .repeatedModifier(word) }
                modifiers.insert(modifier)
            } else if let found = Key(named: String(part)) {
                if key != nil { throw .severalKeys(word) }
                key = found
            } else {
                throw .unknownKey(String(part))
            }
        }
        return KeyStep(modifiers, key)
    }

    /// The one way to write this, for saving.
    public var description: String { steps.map(\.description).joined(separator: " ") }
    /// For people: "⌥Space", "⌘ ⌘", "⌃K C".
    public var display: String { steps.map(\.display).joined(separator: " ") }
    /// Modifiers on their own can only be noticed with this permission.
    public var needsInputMonitoring: Bool { steps.contains { $0.key == nil } }

    public enum ParseError: LocalizedError, Equatable, Sendable {
        case empty
        case missingKey(String)
        case unknownKey(String)
        case severalKeys(String)
        case repeatedModifier(String)
        /// Taking this key would keep it from every other app.
        case blocksKey(String)
        /// Only from the recorder: a key that has no name here.
        case unsupportedKey

        public var errorDescription: String? {
            switch self {
            case .empty: "還沒有設定按鍵。"
            case .missingKey(let step): "「\(step)」少了一個按鍵。要用加號鍵的話，請寫成 plus。"
            case .unknownKey(let name): "沒有「\(name)」這個按鍵。"
            case .severalKeys(let step): "「\(step)」要同時按兩個一般按鍵，這不支援。要先後按的話，請用空格隔開，例如「ctrl+j k」。"
            case .repeatedModifier(let step): "「\(step)」重複了同一個變更鍵。要連按的話，請用空格隔開，例如「cmd cmd」。"
            case .blocksKey(let step): "只用「\(step)」的話，其他 App 就收不到這個按鍵了。請加上 ⌘、⌥、⌃ 或 fn。"
            case .unsupportedKey: "這個按鍵不能當快速鍵。"
            }
        }
    }
}
