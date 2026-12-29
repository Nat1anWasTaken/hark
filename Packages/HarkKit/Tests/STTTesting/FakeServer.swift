import Foundation
import Network
import STTCore

/// A WebSocket server on this Mac that plays the part of a service.
public final class FakeServer: Sendable {
    public struct Reply: Sendable {
        public var send: [String]
        /// Close with this code and reason afterwards.
        public var close: (UInt16, String)?
        public init(_ send: [String] = [], close: (UInt16, String)? = nil) { self.send = send; self.close = close }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake server")
    private let log = Locked<(frames: [Frame], headers: [[String: String]], connections: Int)>(([], [], 0))

    public var frames: [Frame] { log.with { $0.frames } }
    /// Request headers of each connection, with names in lower case.
    public var headers: [[String: String]] { log.with { $0.headers } }
    public var url: String { "ws://127.0.0.1:\(listener.port!.rawValue)" }

    /// - Parameter answer: called with the connection's number, from 0, and
    ///   each frame it gets.
    ///   - deaf: stops reading after the first frame, like a line gone dead.
    public init(refuse: Bool = false, deaf: Bool = false, _ answer: @escaping @Sendable (Int, Frame) -> Reply) async throws {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        let log = log
        ws.setClientRequestHandler(queue) { _, headers in
            log.with { $0.headers.append(Dictionary(headers.map { ($0.name.lowercased(), $0.value) }) { a, _ in a }) }
            return .init(status: refuse ? .reject : .accept, subprotocol: nil)
        }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [queue] c in
            let n = log.with { defer { $0.connections += 1 }; return $0.connections }
            c.start(queue: queue)
            Self.receive(c, n, log, deaf, answer)
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] s in
                if case .ready = s { listener.stateUpdateHandler = nil; done.resume() }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    private static func receive(_ c: NWConnection, _ n: Int, _ log: Locked<(frames: [Frame], headers: [[String: String]], connections: Int)>, _ deaf: Bool, _ answer: @escaping @Sendable (Int, Frame) -> Reply) {
        c.receiveMessage { data, context, _, error in
            guard error == nil, let data,
                  let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            else { return }
            let frame: Frame
            switch meta.opcode {
            case .text: frame = .text(String(decoding: data, as: UTF8.self))
            case .binary: frame = .binary(data)
            default: c.cancel(); return
            }
            log.with { $0.frames.append(frame) }
            let reply = answer(n, frame)
            for t in reply.send { send(c, .init(opcode: .text), Data(t.utf8)) }
            if let (code, reason) = reply.close {
                let m = NWProtocolWebSocket.Metadata(opcode: .close)
                m.closeCode = switch code {
                case 1000: .protocolCode(.normalClosure)
                case 1011: .protocolCode(.internalServerError)
                default: .privateCode(code)
                }
                send(c, m, Data(reason.utf8))
            }
            if !deaf { receive(c, n, log, deaf, answer) }
        }
    }

    private static func send(_ c: NWConnection, _ m: NWProtocolWebSocket.Metadata, _ d: Data) {
        c.send(content: d, contentContext: .init(identifier: "m", metadata: [m]), completion: .idempotent)
    }
}
