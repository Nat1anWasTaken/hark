import Foundation
import RunCore

// The parts of ACP version 1 that Hark uses.
// https://agentclientprotocol.com/protocol/v1/schema

struct Initialize: Encodable {
    static let version = 1

    struct Capabilities: Encodable {
        struct Files: Encodable { let readTextFile = false, writeTextFile = false }
        let fs = Files()
        let terminal = false
    }

    struct Implementation: Encodable { let name = "hark"; var version: String }

    let protocolVersion = version
    let clientCapabilities = Capabilities()
    var clientInfo: Implementation

    struct Result: Decodable {
        var protocolVersion: Int
        /// The call that opens an earlier session, if there is one. Resuming
        /// is preferred: it doesn't repeat the whole conversation first.
        var reopen: String?
        /// Whether it can repeat an earlier session.
        var canLoad: Bool
        var canDelete: Bool
        var canSteer: Bool
        var canList: Bool

        private enum Keys: CodingKey { case protocolVersion, agentCapabilities, _meta }
        private enum Capabilities: CodingKey { case loadSession, sessionCapabilities }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            protocolVersion = try c.decode(Int.self, forKey: .protocolVersion)
            // Anything unexpected in here only means that it can't be done.
            let able = try? c.nestedContainer(keyedBy: Capabilities.self, forKey: .agentCapabilities)
            let session = (try? able?.decode([String: Value].self, forKey: .sessionCapabilities)) ?? [:]
            func has(_ name: String) -> Bool { if case .object? = session[name] { true } else { false } }
            canDelete = has("delete")
            canList = has("list")
            let extras = (try? c.decode([String: Value].self, forKey: ._meta)) ?? [:]
            canSteer = if case .object(let steering)? = extras["steering"], case .bool(true)? = steering["supported"] { true } else { false }
            canLoad = (try? able?.decode(Bool.self, forKey: .loadSession)) == true
            reopen = has("resume") ? "session/resume" : canLoad ? ReopenSession.load : nil
        }
    }
}

struct NewSession: Encodable {
    struct Server: Encodable {}

    var cwd: String
    /// Required, even when there are none.
    let mcpServers: [Server] = []

    struct Result: Decodable { var sessionId: String }
}

/// For `session/resume` and `session/load`.
struct ReopenSession: Encodable {
    static let load = "session/load"

    var sessionId: String
    var cwd: String
    let mcpServers: [NewSession.Server] = []
}

/// Only the first page: the sessions used last come first, and it's one of
/// those that's wanted.
struct ListSessions: Encodable {
    var cwd: String

    struct Result: Decodable {
        struct Session: Decodable { var sessionId: String; var title: String? }
        var sessions: [Session]
    }
}

struct DeleteSession: Encodable { var sessionId: String }

struct Prompt: Encodable {
    struct Block: Encodable { let type = "text"; var text: String }

    var sessionId: String
    var prompt: [Block]

    struct Result: Decodable { var stopReason: String }
}

/// Something for the turn that's already running. Not part of ACP yet, but
/// Claude, Codex, OpenCode and Pi all take it like this.
/// https://github.com/agentclientprotocol/agent-client-protocol/pull/1261
struct Steer: Encodable {
    static let method = "_session/steering"

    struct Meta: Encodable {
        /// Without a turn to join, the agent would start one of its own, and
        /// never say when that's over.
        struct Steering: Encodable { let idleBehavior = "promptRequired" }
        let steering = Steering()
    }

    var sessionId: String
    var prompt: [Prompt.Block]
    let _meta = Meta()

    struct Result: Decodable { var outcome: String }
}

struct Cancel: Encodable { var sessionId: String }

/// Input whose shape only the tool knows.
enum Value: Decodable {
    case null, bool(Bool), number(Decimal), string(String), list([Value]), object([String: Value])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        self = if c.decodeNil() { .null }
        else if let v = try? c.decode(Bool.self) { .bool(v) }
        else if let v = try? c.decode(Decimal.self) { .number(v) }
        else if let v = try? c.decode(String.self) { .string(v) }
        else if let v = try? c.decode([Value].self) { .list(v) }
        else { .object(try c.decode([String: Value].self)) }
    }

    var text: String {
        switch self {
        case .null: "null"
        case .bool(let v): "\(v)"
        case .number(let v): "\(v)"
        case .string(let v): v
        case .list(let v): "[" + v.map(\.text).joined(separator: ", ") + "]"
        case .object(let v): "{" + v.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.text)" }.joined(separator: ", ") + "}"
        }
    }
}

struct ToolCall: Decodable {
    struct Diff: Decodable { var path: String; var oldText: String?; var newText: String }

    var toolCallId: String
    var title: String?
    var name: String?
    var status: String?
    // Nil when this message doesn't mention them, which isn't the same as
    // there being none.
    var input: Value?
    var paths: [String]?
    var diffs: [Diff]?

    private enum Keys: CodingKey { case toolCallId, title, name, status, rawInput, locations, content }
    private struct Location: Decodable { var path: String }
    /// Of the kinds of content, only diffs say what will be done.
    private struct Content: Decodable {
        var diff: Diff?
        private enum Keys: CodingKey { case type }
        init(from decoder: any Decoder) throws {
            let type = try decoder.container(keyedBy: Keys.self).decode(String.self, forKey: .type)
            diff = type == "diff" ? try Diff(from: decoder) : nil
        }
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        toolCallId = try c.decode(String.self, forKey: .toolCallId)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        input = try c.decodeIfPresent(Value.self, forKey: .rawInput)
        // Anything unexpected in these is no reason to fail.
        paths = (try? c.decodeIfPresent([Location].self, forKey: .locations))?.map(\.path)
        diffs = (try? c.decodeIfPresent([Content].self, forKey: .content))?.compactMap(\.diff)
    }
}

struct SessionUpdate: Decodable {
    enum Update {
        case text(String, message: String?)
        /// What the user said, when a session is repeated.
        case heard(String, message: String?)
        case tool(ToolCall)
        case commands([Command])
        /// Nil if there's no longer one.
        case title(String?)
        case other
    }

    var sessionId: String
    var update: Update

    private enum Keys: CodingKey { case sessionId, update }
    private enum UpdateKeys: CodingKey { case sessionUpdate, content, messageId, availableCommands, title }
    private struct Content: Decodable { var type: String; var text: String? }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        let u = try c.nestedContainer(keyedBy: UpdateKeys.self, forKey: .update)
        let kind = try u.decode(String.self, forKey: .sessionUpdate)
        switch kind {
        case "agent_message_chunk", "user_message_chunk":
            let content = try u.decode(Content.self, forKey: .content)
            let id = try u.decodeIfPresent(String.self, forKey: .messageId)
            let text = content.text ?? ""
            update = content.type != "text" ? .other : kind == "user_message_chunk" ? .heard(text, message: id) : .text(text, message: id)
        case "tool_call", "tool_call_update":
            update = .tool(try c.decode(ToolCall.self, forKey: .update))
        case "available_commands_update":
            update = .commands(Self.commands(try u.decode([Lenient<AvailableCommand>].self, forKey: .availableCommands).compactMap(\.value)))
        case "session_info_update":
            // It may be about something else, and then the title stays.
            update = u.contains(.title) ? .title(try u.decodeIfPresent(String.self, forKey: .title)) : .other
        default:
            update = .other
        }
    }
}

private struct Lenient<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
}

private struct AvailableCommand: Decodable {
    struct Input: Decodable { var hint: String? }
    var name: String
    var description: String?
    var input: Input?
}

extension SessionUpdate {
    /// More than anyone has; keeps a broken agent from filling the disk.
    static let maxCommands = 1000

    private static func commands(_ all: [AvailableCommand]) -> [Command] {
        var seen: Set<String> = []
        return all.prefix(maxCommands).compactMap { c in
            let name = c.name.trimmingPrefix("/")
            guard !name.isEmpty, name.count <= 100, !name.contains(where: \.isWhitespace), seen.insert(String(name)).inserted else { return nil }
            // Descriptions of skills can be essays; only one line is shown.
            let words = (c.description ?? "").prefix(600).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let hint = c.input.map { $0.hint ?? "" }
            return Command(name: String(name), description: String(words.prefix(300)), hint: hint.map { String($0.prefix(100)) })
        }
    }
}

struct AskPermission: Decodable {
    struct Option: Decodable { var optionId: String; var name: String; var kind: String }

    var toolCall: ToolCall
    var options: [Option]

    struct Answer: Encodable {
        struct Outcome: Encodable { var outcome: String; var optionId: String? }
        var outcome: Outcome

        static let cancelled = Answer(outcome: Outcome(outcome: "cancelled"))
        static func selected(_ option: String) -> Answer { Answer(outcome: Outcome(outcome: "selected", optionId: option)) }
    }
}

struct CancelRequest: Decodable { var requestId: RPCID }
