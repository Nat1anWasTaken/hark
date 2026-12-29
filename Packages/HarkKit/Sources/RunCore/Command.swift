/// Something an agent can be told to do by name, as in `/review`.
public struct Command: Sendable, Equatable, Codable, Identifiable {
    /// Without the slash.
    public var name: String
    public var description: String
    /// What to type after the name; nil when it takes nothing.
    public var hint: String?
    /// Who carries it out, if it isn't the agent.
    public var origin: String?
    public var id: String { name }

    public init(name: String, description: String = "", hint: String? = nil, origin: String? = nil) {
        self.name = name
        self.description = description
        self.hint = hint
        self.origin = origin
    }
}
