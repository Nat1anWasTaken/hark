/// Something an agent can be told to do by name, as in `/review`.
public struct Command: Sendable, Equatable, Codable, Identifiable {
    /// Something to pick after the name instead of typing it out.
    public struct Choice: Sendable, Equatable, Codable, Identifiable {
        public var id: String
        public var title: String
        public var detail: String

        public init(id: String, title: String, detail: String = "") {
            self.id = id
            self.title = title
            self.detail = detail
        }
    }

    /// Without the slash.
    public var name: String
    public var description: String
    /// What to type after the name; nil when it takes nothing.
    public var hint: String?
    /// Who carries it out, if it isn't the agent.
    public var origin: String?
    /// What it can be used on, if that's a list to pick from.
    public var choices: [Choice]?
    public var id: String { name }

    public init(name: String, description: String = "", hint: String? = nil, origin: String? = nil, choices: [Choice]? = nil) {
        self.name = name
        self.description = description
        self.hint = hint
        self.origin = origin
        self.choices = choices
    }
}
