import Foundation

public struct STTError: LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// How a provider turns audio into text.
public enum Mode: Sendable {
    /// Audio streams to the service, which answers as you speak.
    case streaming
    /// The service takes whole clips: speech is cut at pauses here and each
    /// piece is uploaded once it ends.
    case chunked
    /// Nothing leaves this Mac.
    case local
}

/// A service with settings of its own, and maybe a key.
public protocol Configurable: Sendable {
    /// The key of the service's settings. Never changes.
    var id: String { get }
    var name: String { get }
    /// Used when no key is stored, from your shell's environment.
    var environmentKey: String? { get }
    /// False for services that work without a key.
    var needsKey: Bool { get }
    /// The settings to show; may depend on the values so far.
    func fields(_ s: Settings) -> [Field]
    /// Fix values that no longer fit after another one changed.
    func normalize(_ s: inout Settings)
    /// Throws if the key, or the server, doesn't work.
    func testKey(_ s: Settings) async throws
    func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice]
}

public protocol STTProvider: Configurable {
    var mode: Mode { get }
    var sampleRate: Int { get }
    /// Send audio until it ends, then wait for the last results.
    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws
}

extension STTProvider {
    public var mode: Mode { .streaming }
    public var sampleRate: Int { 16_000 }
}

extension Configurable {
    public var needsKey: Bool { environmentKey != nil }
    public func normalize(_ s: inout Settings) {}
    public func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice] { throw STTError("這份清單無法更新。") }

    /// Settings with every field present. Fields can depend on other values,
    /// so this repeats until nothing changes.
    public func filled(_ s: Settings) -> Settings {
        var s = s
        for _ in 0..<3 { s.fill(fields(s)) }
        normalize(&s)
        s.fill(fields(s))
        return s
    }

    /// The key to use. The caller puts it in the settings just before use.
    public func apiKey(_ s: Settings) throws -> String {
        guard let k = s.text(Field.apiKey) else { throw STTError("還沒有設定 \(name) 的 API key。") }
        return k
    }
}

public enum STTEvent: Sendable, Equatable {
    case connected
    /// The line dropped and is being picked up again; `connected` follows.
    case disconnected
    /// Replaces the text still being worked out.
    case interim(String)
    /// Settled text; also clears what was being worked out.
    case final(String)
    case info(String)
    /// Something failed but the session goes on.
    case warning(String)
    /// Over. A message means it ended badly.
    case ended(String?)
}

/// Where a provider reports results.
public final class EventSink: Sendable {
    private let send: @Sendable (STTEvent) -> Void
    private let state = Locked((connected: false, interim: "", finals: 0))

    public init(_ send: @escaping @Sendable (STTEvent) -> Void) { self.send = send }

    public func connected() {
        state.with { $0.connected = true }
        send(.connected)
    }

    var wasConnected: Bool { state.with { $0.connected } }

    func disconnected() { send(.disconnected) }

    func reset() { state.with { $0.connected = false } }

    /// Whether there is text that was never settled.
    var hasInterim: Bool { state.with { !$0.interim.isEmpty } }
    /// Whether all there is was settled.
    var isSettled: Bool { state.with { $0.interim.isEmpty && $0.finals > 0 } }

    public func interim(_ text: String) {
        let changed = state.with { s in
            defer { s.interim = text }
            return s.interim != text
        }
        if changed { send(.interim(text)) }
    }

    /// Blank text is dropped. The text is trimmed, because the pieces are
    /// joined by their characters and not by the blanks around them.
    public func final(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        state.with { $0.interim = ""; $0.finals += 1 }
        send(.final(t))
    }

    public func info(_ text: String) { send(.info(text)) }
    public func warning(_ text: String) { send(.warning(text)) }
    func ended(_ error: String?) { send(.ended(error)) }
}

/// A value behind a lock.
public final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    public init(_ value: Value) { self.value = value }
    public func with<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

/// Run a provider until the audio ends, reconnecting if the line drops.
public func transcribe(_ provider: any STTProvider, _ settings: Settings, _ audio: AudioFeed, _ sink: EventSink, retryDelay: Duration = .milliseconds(800)) async {
    var attempts = 0
    while true {
        do {
            try await provider.run(settings, audio, sink)
            sink.ended(nil)
            return
        } catch {
            if Task.isCancelled { sink.ended(nil); return }
            guard sink.wasConnected || attempts > 0, !audio.isFinished, attempts < 3, isWorthRetrying(error) else {
                sink.ended("\(provider.name)：\(describe(error))")
                return
            }
            attempts += 1
            sink.disconnected()
            sink.info("連線中斷，正在重新連線（\(attempts)/3）…")
            try? await Task.sleep(for: retryDelay * attempts)
            sink.reset()
        }
    }
}

/// A line that dropped can be picked up again. When the service itself said
/// what's wrong, such as a bad key, asking again gets the same answer.
private func isWorthRetrying(_ error: any Error) -> Bool {
    switch error {
    case is STTError: false
    case let e as ClosedError: e.code < 4000
    case let e as StatusError: e.status == 408 || e.status == 429 || e.status >= 500
    default: true
    }
}

public func describe(_ error: any Error) -> String {
    switch error {
    case let e as URLError where e.code == .notConnectedToInternet: "沒有網路連線。"
    case let e as URLError where e.code == .timedOut: "連線逾時。"
    case let e as URLError where e.code == .cannotFindHost || e.code == .cannotConnectToHost: "連不上伺服器。"
    default: error.localizedDescription
    }
}
