import Foundation
import STTCore

/// Cartesia Ink, on the endpoint that finds the turns itself: text grows
/// during a turn and is settled when the turn ends.
struct Cartesia: STTProvider {
    let id = "cartesia"
    let name = "Cartesia"
    let environmentKey: String? = "CARTESIA_API_KEY"
    var endpoint = "wss://api.cartesia.ai/stt/turns/websocket"

    private static let version = "2026-08-14"

    /// Ink-2 takes no language hints.
    private static func takesHints(_ s: Settings) -> Bool { s.string("model") != "ink-2" }

    func fields(_ s: Settings) -> [Field] {
        var f: [Field] = [
            .secret(),
            .select("model", "模型", "Ink-2 比較穩定，會自動分辨英文、西班牙文、法文、印地文和日文。說中文或其他語言請選 Ink preview，它支援 44 種語言。", default: "ink-2", [
                Choice("ink-2", "Ink-2"), Choice("ink-preview", "Ink preview"),
            ], custom: true, source: "models"),
        ]
        if Self.takesHints(s) {
            f.append(.tags("language_hints", "語言提示", "你會說的語言，最多 6 種，例如 en, zh。", placeholder: "自動（例如 en, zh）"))
        }
        return f + [
            .tags("keyterms", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .double("turn_end_threshold", "多有把握才算說完", "調低會比較快定稿，調高句子比較完整。", default: 0.3, 0.05...0.5, step: 0.05),
        ]
    }

    func testKey(_ s: Settings) async throws { _ = try await fetchOptions("models", s) }

    func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice] {
        let r = try HTTP.request("https://api.cartesia.ai/models?capability=stt", bearer: apiKey(s), headers: ["Cartesia-Version": Self.version])
        guard let list = try await HTTP.json(r)["data"].array else { throw STTError("伺服器的回應看不懂。") }
        return Self.streaming(list)
    }

    static func streaming(_ list: [JSON]) -> [Choice] {
        list.filter { $0["modes"].array?.contains("stream") ?? true }.compactMap { $0["id"].string.map { Choice($0) } }
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect(url(s), headers: ["X-API-Key": apiKey(s)])
        sink.connected()
        try await socket.stream(audio, Handler(), sink)
    }

    func url(_ s: Settings) -> String {
        var q = [
            ("model", s.string("model")),
            ("encoding", "pcm_s16le"),
            ("sample_rate", "16000"),
            ("cartesia_version", Self.version),
            ("turn_end_threshold", String(format: "%.2f", min(max(s.double("turn_end_threshold"), 0.05), 0.5))),
        ]
        if Self.takesHints(s) { q += s.list("language_hints").prefix(6).map { ("language_hint", $0) } }
        q += s.list("keyterms").map { ("keyterm", $0) }
        return HTTP.url(endpoint, q)
    }

    struct Handler: StreamHandler {
        /// What was heard so far in the open turn.
        private var turn: String?
        // Several turns can still come after the audio ended, or one that
        // hasn't shown up at all yet. The service closes when it's done.
        var drainTimeout: Duration { .seconds(5) }

        init() {}

        mutating func end() -> [Frame] {
            [.json(["type": "close"])]
        }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            let said = (v["transcript"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch v["type"].string {
            case "turn.update", "turn.eager_end", "turn.resume":
                turn = said
                sink.interim(said)
            case "turn.end":
                turn = nil
                sink.final(said)
                sink.interim("")
            case "done": return .done
            case "error": throw STTError(v["message"].string ?? v["title"].string ?? "發生錯誤")
            default: break
            }
            return .more
        }

        /// A turn still open when the stream closed: keep what was heard.
        mutating func closed(_ sink: EventSink) {
            guard let turn else { return }
            sink.final(turn)
            sink.interim("")
        }
    }
}
