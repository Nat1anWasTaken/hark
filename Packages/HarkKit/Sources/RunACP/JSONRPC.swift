import Foundation

/// Cuts a byte stream into lines. Each byte is looked at once, so one huge
/// line that arrives in many pieces stays cheap.
struct LineBuffer {
    static let limit = 64 << 20
    private var held = Data()
    /// A line went past the limit. Nothing more is taken in.
    private(set) var isFlooded = false

    mutating func add(_ data: Data) -> [Data] {
        var lines: [Data] = []
        guard !isFlooded else { return [] }
        var rest = data[...]
        while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
            held.append(rest[..<end])
            lines.append(held)
            held = Data()
            rest = rest[(end + 1)...]
        }
        held.append(rest)
        if held.count > Self.limit {
            isFlooded = true
            held = Data()
        }
        return lines
    }
}

/// Whatever the other side picked, sent back as it came. `Decimal` keeps any
/// number exact.
enum RPCID: Hashable, Codable {
    case null, number(Decimal), string(String)

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else {
            self = .number(try c.decode(Decimal.self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        }
    }
}

struct RPCError: Error, Equatable, Codable {
    static let methodNotFound = RPCError(code: -32601, message: "Method not found")
    static let invalidParams = RPCError(code: -32602, message: "Invalid params")

    var code: Int
    var message: String

    init(code: Int, message: String) {
        self.code = code
        self.message = message
    }

    /// Never fails: an error that's badly put is still an error.
    init(from decoder: any Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        code = (try? c?.decode(Int.self, forKey: .code)) ?? 0
        message = (try? c?.decode(String.self, forKey: .message)) ?? ""
        // The ACP libraries say "Internal error" and put the reason in here.
        struct Data: Decodable { var details: String }
        enum More: CodingKey { case data }
        let more = try? decoder.container(keyedBy: More.self)
        let detail = (try? more?.decode(String.self, forKey: .data)) ?? (try? more?.decode(Data.self, forKey: .data))?.details
        if let detail, !detail.isEmpty, detail != message { message += message.isEmpty ? detail : "：\(detail)" }
    }
}

/// The params or the result of a message, read once it's known what to expect.
struct RPCBody {
    fileprivate enum Part { case params, result }
    fileprivate var part: Part
    fileprivate var line: Data

    private struct Params<T: Decodable>: Decodable { var params: T }
    private struct Result<T: Decodable>: Decodable { var result: T }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        switch part {
        case .params: try JSONDecoder().decode(Params<T>.self, from: line).params
        case .result: try JSONDecoder().decode(Result<T>.self, from: line).result
        }
    }
}

/// One end of a JSON-RPC 2.0 connection with one message per line. It hands
/// out ids and matches answers to calls; a `Call` is whatever the owner wants
/// to get back along with the answer.
struct RPCPeer<Call> {
    enum Message {
        case answer(Call, Result<RPCBody, RPCError>)
        case request(RPCID, method: String, RPCBody)
        case notification(method: String, RPCBody)
    }

    private var lines = LineBuffer()
    private var calls: [RPCID: Call] = [:]
    private var lastID = 0
    var isFlooded: Bool { lines.isFlooded }

    // MARK: Receiving

    /// Lines that aren't messages are skipped; some agents print other things.
    mutating func receive(_ data: Data) -> [Message] {
        lines.add(data).compactMap { message($0) }
    }

    private struct Envelope: Decodable {
        var id: RPCID?
        var method: String?
        var error: RPCError?

        private enum Keys: CodingKey { case id, method, error }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            // A null id asks for an answer, no id at all doesn't.
            id = c.contains(.id) ? try c.decode(RPCID.self, forKey: .id) : nil
            method = try c.decodeIfPresent(String.self, forKey: .method)
            error = try c.decodeIfPresent(RPCError.self, forKey: .error)
        }
    }

    private mutating func message(_ line: Data) -> Message? {
        guard !line.isEmpty, let e = try? JSONDecoder().decode(Envelope.self, from: line) else { return nil }
        if let method = e.method {
            let body = RPCBody(part: .params, line: line)
            return e.id.map { .request($0, method: method, body) } ?? .notification(method: method, body)
        }
        guard let id = e.id, let call = calls.removeValue(forKey: id) else { return nil }
        return .answer(call, e.error.map { .failure($0) } ?? .success(RPCBody(part: .result, line: line)))
    }

    // MARK: Sending

    mutating func request(_ call: Call, _ method: String, _ params: some Encodable) -> Data {
        lastID += 1
        let id = RPCID.number(Decimal(lastID))
        calls[id] = call
        return Self.line(Request(id: id, method: method, params: params))
    }

    func notification(_ method: String, _ params: some Encodable) -> Data {
        Self.line(Notification(method: method, params: params))
    }

    func answer(_ id: RPCID, _ result: some Encodable) -> Data { Self.line(Answer(id: id, result: result)) }

    func answer(_ id: RPCID, _ error: RPCError) -> Data { Self.line(ErrorAnswer(id: id, error: error)) }

    private struct Request<P: Encodable>: Encodable { let jsonrpc = "2.0"; var id: RPCID; var method: String; var params: P }
    private struct Notification<P: Encodable>: Encodable { let jsonrpc = "2.0"; var method: String; var params: P }
    private struct Answer<R: Encodable>: Encodable { let jsonrpc = "2.0"; var id: RPCID; var result: R }
    private struct ErrorAnswer: Encodable { let jsonrpc = "2.0"; var id: RPCID; var error: RPCError }

    private static func line(_ message: some Encodable) -> Data {
        // Only strings, numbers and booleans go out; encoding those can't fail.
        try! JSONEncoder().encode(message) + [UInt8(ascii: "\n")]
    }
}
