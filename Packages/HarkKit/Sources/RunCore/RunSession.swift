/// One prompt being worked on. The bar only ever sees this interface, so it
/// can't tell whether a plain command or an ACP agent is behind it.
public protocol RunSession: Sendable {
    /// What happens, in order. Ends after `.finished` or `.failed`.
    /// Meant for a single consumer.
    var events: AsyncStream<RunEvent> { get }

    /// Answer a `.permission` event with the id of one of its options.
    func respond(to request: PermissionRequest.ID, with option: PermissionOption.ID) async

    /// Tell the agent something while it's at work, once `.steerable` came.
    /// Answered with `.steered` or `.steerRefused`, unless the run ends first.
    func steer(_ text: String) async

    /// Stop the work. `events` still ends with `.finished` or `.failed`.
    func cancel() async
}

extension RunSession {
    /// Most can't be steered, and never say they can.
    public func steer(_ text: String) async {}
}

public enum RunEvent: Sendable, Equatable {
    /// Text to append.
    case text(String)
    /// Replace everything after the last line break, for output that redraws
    /// its current line.
    case rewriteLine(String)
    /// A step the agent takes. Sending the same id again updates it.
    case activity(Activity)
    /// The agent waits until this is answered.
    case permission(PermissionRequest)
    /// The agent no longer waits for this request.
    case permissionWithdrawn(PermissionRequest.ID)
    /// From now on the agent can be told things while it's at work.
    case steerable
    /// The agent took what it was told, and this is its place in the reply.
    case steered(String)
    /// The agent didn't take it, and why.
    case steerRefused(String, String)
    case finished
    case failed(String)
}

public struct Activity: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable { case running, done, failed }

    public var id: String
    public var title: String
    public var state: State

    public init(id: String, title: String, state: State) {
        self.id = id
        self.title = title
        self.state = state
    }
}

public struct PermissionOption: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case allowOnce, allowAlways, rejectOnce, rejectAlways }

    public var id: String
    public var label: String
    public var kind: Kind

    public init(id: String, label: String, kind: Kind) {
        self.id = id
        self.label = label
        self.kind = kind
    }

    public var allows: Bool { kind == .allowOnce || kind == .allowAlways }
}

public struct PermissionRequest: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// Exactly what would happen, such as a whole command, if the title
    /// doesn't say it all.
    public var detail: String?
    public var options: [PermissionOption]

    public init(id: String, title: String, detail: String? = nil, options: [PermissionOption]) {
        self.id = id
        self.title = title
        self.detail = detail
        self.options = options
    }
}
