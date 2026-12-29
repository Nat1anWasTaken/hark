import Foundation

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

    struct Result: Decodable { var protocolVersion: Int }
}

struct NewSession: Encodable {
    struct Server: Encodable {}

    var cwd: String
    /// Required, even when there are none.
    let mcpServers: [Server] = []

    struct Result: Decodable { var sessionId: String }
}

struct Prompt: Encodable {
    struct Block: Encodable { let type = "text"; var text: String }

    var sessionId: String
    var prompt: [Block]

    struct Result: Decodable { var stopReason: String }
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
        case tool(ToolCall)
        case other
    }

    var sessionId: String
    var update: Update

    private enum Keys: CodingKey { case sessionId, update }
    private enum UpdateKeys: CodingKey { case sessionUpdate, content, messageId }
    private struct Content: Decodable { var type: String; var text: String? }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        let u = try c.nestedContainer(keyedBy: UpdateKeys.self, forKey: .update)
        switch try u.decode(String.self, forKey: .sessionUpdate) {
        case "agent_message_chunk":
            let content = try u.decode(Content.self, forKey: .content)
            let id = try u.decodeIfPresent(String.self, forKey: .messageId)
            update = content.type == "text" ? .text(content.text ?? "", message: id) : .other
        case "tool_call", "tool_call_update":
            update = .tool(try c.decode(ToolCall.self, forKey: .update))
        default:
            update = .other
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
