/// One way to call Hark. Several may do the same thing.
public nonisolated struct Shortcut: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable { case open, talk }

    /// "option+space", "cmd cmd", "ctrl+k c": see `KeySequence`.
    public var keys: String
    /// Fires while held rather than when pressed.
    public var hold: Bool?
    public var action: Action
    /// Nil means the default profile.
    public var profile: String?

    public init(keys: String, hold: Bool? = nil, action: Action, profile: String? = nil) {
        self.keys = keys
        self.hold = hold
        self.action = action
        self.profile = profile
    }
}

public nonisolated struct ShortcutProblem: Sendable, Equatable {
    public enum Kind: Sendable {
        case unparsable, conflict, registrationFailed, needsInputMonitoring
        /// Works, but has to wait and see whether a double press is coming.
        case delayed
    }

    public var kind: Kind
    /// Where the shortcuts are in the list they came from. In a conflict the
    /// first one works and the last one is left out.
    public var indices: [Int]
    public var shortcuts: [Shortcut]
    public var message: String

    /// Good to know, but nothing is broken.
    public var isAdvisory: Bool { kind == .delayed }

    init(_ kind: Kind, _ indices: [Int], in list: [Shortcut], _ message: String) {
        self.kind = kind
        self.indices = indices
        shortcuts = indices.map { list[$0] }
        self.message = message
    }
}
