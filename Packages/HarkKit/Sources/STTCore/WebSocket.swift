import Foundation

public enum Frame: Sendable, Equatable {
    case text(String)
    case binary(Data)
    public static func json(_ v: JSON) -> Frame { .text(v.text) }
    public static func pcm(_ samples: [Int16]) -> Frame { .binary(AudioFeed.bytes(samples)) }
}

/// A connection to a streaming service.
public final class WebSocket: NSObject, URLSessionWebSocketDelegate, Sendable {
    private enum Opening { case waiting, by(CheckedContinuation<Void, any Error>), done(Result<Void, any Error>) }
    private let opening = Locked(Opening.waiting)
    private let task = Locked<URLSessionWebSocketTask?>(nil)

    /// Connect and wait for the handshake.
    public static func connect(_ url: String, headers: [String: String] = [:], protocols: [String] = [], timeout: Duration = .seconds(15)) async throws -> WebSocket {
        var r = try HTTP.request(url, headers: headers)
        if !protocols.isEmpty { r.setValue(protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol") }
        let socket = WebSocket()
        let t = HTTP.session.webSocketTask(with: r)
        t.delegate = socket
        t.maximumMessageSize = 16 << 20
        socket.task.with { $0 = t }
        t.resume()
        let limit = Task {
            try await Task.sleep(for: timeout)
            socket.opened(.failure(STTError("連線逾時。")))
            t.cancel()
        }
        defer { limit.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let done: Result<Void, any Error>? = socket.opening.with {
                    if case .done(let r) = $0 { return r }
                    $0 = .by(c)
                    return nil
                }
                if let done { c.resume(with: done) }
            }
        } onCancel: {
            t.cancel()
        }
        return socket
    }

    private func opened(_ result: Result<Void, any Error>) {
        let waiting: CheckedContinuation<Void, any Error>? = opening.with {
            defer { if case .done = $0 {} else { $0 = .done(result) } }
            if case .by(let c) = $0 { return c }
            return nil
        }
        waiting?.resume(with: result)
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        opened(.success(()))
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        // A refused handshake carries an ordinary status, sometimes with the
        // reason in a header; the body isn't available.
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101, http.statusCode != 0 {
            let reason = ["dg-error", "x-error", "x-amzn-errortype"].lazy.compactMap { http.value(forHTTPHeaderField: $0) }.first
            opened(.failure(StatusError(http.statusCode, reason ?? "")))
        } else {
            opened(.failure(error ?? STTError("伺服器關閉了連線。")))
        }
    }

    private var socket: URLSessionWebSocketTask { task.with { $0! } }

    public func send(_ frame: Frame) async throws {
        switch frame {
        case .text(let s): try await socket.send(.string(s))
        case .binary(let d): try await socket.send(.data(d))
        }
    }

    /// The next text message. Throws with the server's reason once closed.
    public func receive() async throws -> String {
        do {
            switch try await socket.receive() {
            case .string(let s): return s
            case .data(let d): return String(decoding: d, as: UTF8.self)
            @unknown default: return ""
            }
        } catch {
            let code = socket.closeCode.rawValue
            guard code > 0 else { throw error }
            let reason = socket.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            throw ClosedError(code: code, reason: reason)
        }
    }

    public func close() { socket.cancel(with: .normalClosure, reason: nil) }

    /// Read until `ready` accepts a message, for services that must confirm
    /// the session before audio. `ready` throws for a message that means
    /// failure.
    @discardableResult
    public func wait(timeout: Duration = .seconds(15), for ready: @escaping @Sendable (JSON) throws -> Bool) async throws -> JSON {
        try await withThrowingTaskGroup(of: JSON.self) { group in
            group.addTask {
                while true {
                    let v = try JSON(parsing: try await self.receive())
                    if try ready(v) { return v }
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw STTError("等不到伺服器開始。")
            }
            defer { group.cancelAll() }
            // Receiving doesn't notice being cancelled; closing ends it.
            do { return try await group.next()! } catch { close(); throw error }
        }
    }
}

/// The server ended the connection.
public struct ClosedError: LocalizedError, Equatable {
    public var code: Int
    public var reason: String
    public var errorDescription: String? { "伺服器關閉了連線（\(code)）" + (reason.isEmpty ? "。" : "：\(reason)") }
}

public enum Flow: Sendable { case more, done }

/// What differs between streaming services: what to send, and how to read
/// the replies. Always called one at a time.
public protocol StreamHandler: Sendable {
    /// Frames to send for one chunk of audio.
    mutating func audio(_ samples: [Int16]) -> [Frame]
    /// Frames to send when the audio ends.
    mutating func end() -> [Frame]
    mutating func message(_ text: String, _ sink: EventSink) throws -> Flow
    /// After the audio ended: whether all results have arrived. Leave it
    /// alone for services that close the connection when they're done.
    var finished: Bool { get }
    /// For services that don't say which result is the last: when set, the
    /// session is over once nothing has come for this long.
    var quietPeriod: Duration? { get }
    /// The longest to wait for the last results.
    var drainTimeout: Duration { get }
    /// The connection is over, well or not. What was held back or never
    /// settled can be turned into final text here.
    mutating func closed(_ sink: EventSink)
}

extension StreamHandler {
    public mutating func audio(_ samples: [Int16]) -> [Frame] { [.pcm(samples)] }
    public var finished: Bool { false }
    public var quietPeriod: Duration? { nil }
    public var drainTimeout: Duration { .seconds(8) }
    public mutating func closed(_ sink: EventSink) {}
}

extension WebSocket {
    private enum Input: Sendable {
        case message(String), failed(any Error), sendFailed(any Error)
        /// All audio is sent, along with whatever ends it.
        case ended
        case quiet(Int), timeout
    }

    /// Send audio and handle replies until the audio ends and the results
    /// are in.
    ///
    /// Sending, receiving and the time limit run side by side: a line that
    /// takes no more data must not keep the rest from noticing.
    public func stream<H: StreamHandler>(_ audio: AudioFeed, _ handler: consuming H, _ sink: EventSink) async throws {
        let handler = Locked(handler)
        let (inputs, feed) = AsyncStream<Input>.makeStream()
        let progress = Locked(ContinuousClock.now)

        let sending = Task {
            // One at a time, so that what a broken line didn't take is still
            // there for the next one.
            while let chunk = await audio.next() {
                do {
                    for f in handler.with({ $0.audio(chunk) }) { try await send(f) }
                } catch {
                    audio.putBack(chunk)
                    feed.yield(.sendFailed(error))
                    return
                }
                progress.with { $0 = .now }
            }
            if Task.isCancelled { return }
            let last = handler.with { $0.end() }
            progress.with { $0 = .now }
            feed.yield(.ended)
            do {
                for f in last { try await send(f) }
            } catch {
                feed.yield(.sendFailed(error))
            }
        }
        let receiving = Task {
            do { while true { feed.yield(.message(try await self.receive())) } } catch { feed.yield(.failed(error)) }
        }
        let limiting = Task {
            await audio.untilFinished()
            // From the last chunk that went out: a slow line may take longer
            // for all of them, a dead one doesn't get to.
            while !Task.isCancelled {
                let end = progress.with { $0 } + handler.with { $0.drainTimeout }
                if end <= .now { feed.yield(.timeout); return }
                try await Task.sleep(until: end)
            }
        }
        defer {
            for t in [sending, receiving] { t.cancel() }
            limiting.cancel()
            feed.finish()
            close()
        }

        do {
            try await withTaskCancellationHandler {
                try await follow(inputs, feed, handler, sink)
                try Task.checkCancellation()
            } onCancel: {
                feed.finish()
                // Sending and receiving only notice this.
                close()
            }
        } catch {
            if !Task.isCancelled { handler.with { $0.closed(sink) } }
            // Whatever it couldn't send must be back in the feed before the
            // next connection starts to read.
            sending.cancel()
            close()
            await sending.value
            throw error
        }
        handler.with { $0.closed(sink) }
    }

    private func follow<H: StreamHandler>(_ inputs: AsyncStream<Input>, _ feed: AsyncStream<Input>.Continuation, _ handler: Locked<H>, _ sink: EventSink) async throws {
        var closing = false
        var sendError: (any Error)?
        var messages = 0
        func awaitQuiet(_ period: Duration?) {
            guard closing, let period else { return }
            let n = messages
            Task {
                try? await Task.sleep(for: period)
                feed.yield(.quiet(n))
            }
        }
        for await input in inputs {
            switch input {
            case .ended:
                closing = true
                if handler.with({ $0.finished }) { return }
                awaitQuiet(handler.with { $0.quietPeriod })
            case .message(let text):
                messages += 1
                let (flow, over, quiet) = try handler.with { (try $0.message(text, sink), $0.finished, $0.quietPeriod) }
                if flow == .done || closing && over { return }
                awaitQuiet(quiet)
            case .quiet(let n):
                if n == messages { return }
            case .sendFailed(let error):
                // The reason is usually a message that's still on its way.
                sendError = error
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    feed.yield(.timeout)
                }
            case .failed(let error):
                let isOrdinary = if let e = error as? ClosedError { [1000, 1001, 1005].contains(e.code) } else {
                    // Some just hang up when they're done.
                    sink.isSettled
                }
                if closing, sendError == nil, isOrdinary { return }
                throw error is ClosedError ? error : sendError ?? error
            case .timeout:
                if let sendError { throw sendError }
                if closing, !sink.hasInterim { return }
                throw STTError("等不到最後的結果，文字可能不完整。")
            }
        }
    }
}
