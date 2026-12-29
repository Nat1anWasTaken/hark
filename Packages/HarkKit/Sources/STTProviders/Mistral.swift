import Foundation
import STTCore

/// Mistral Voxtral realtime. Text comes in small pieces that are settled at
/// once, so they're held in `Phrases` until a sentence ends.
struct Mistral: STTProvider {
    let id = "mistral"
    let name = "Mistral"
    let environmentKey: String? = "MISTRAL_API_KEY"

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .select("model", "模型", "Voxtral 即時辨識模型。可以更新清單取得目前有的模型。", default: "voxtral-mini-transcribe-realtime-3", [
                Choice("voxtral-mini-transcribe-realtime-3", "Voxtral Mini Transcribe Realtime 3"),
            ], custom: true, source: "models"),
            .select("language", "語言", "自動偵測猜錯時再指定。", default: "", Languages.iso, custom: true),
            .tags("context_bias", "專有名詞", "希望辨識得更準的詞，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .int("delay_ms", "延遲（ms）", "文字比聲音慢多少，越慢越準。要是 80 的倍數，最多 1200。", default: 480, 80...1200, step: 80),
        ]
    }

    private func models(_ s: Settings) throws -> URLRequest { try HTTP.request("https://api.mistral.ai/v1/models", bearer: apiKey(s)) }

    func testKey(_ s: Settings) async throws { try await HTTP.send(models(s)) }

    func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice] {
        guard let list = try await HTTP.json(models(s))["data"].array else { throw STTError("伺服器的回應看不懂。") }
        return Self.realtime(list)
    }

    /// The same model can be listed more than once.
    static func realtime(_ list: [JSON]) -> [Choice] {
        let ids = list.filter { $0["capabilities"]["audio_transcription_realtime"].bool == true && $0["deprecation"].isNull }.compactMap(\.["id"].string)
        return Set(ids).sorted().map { Choice($0) }
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect(Self.url(s), headers: ["Authorization": "Bearer \(apiKey(s))"])
        try await Self.session(socket, s, audio, sink)
    }

    static func url(_ s: Settings) -> String {
        HTTP.url("wss://api.mistral.ai/v1/audio/transcriptions/realtime", [("model", s.string("model"))])
    }

    /// Everything after connecting. The server speaks first.
    static func session(_ socket: WebSocket, _ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        try await socket.wait(for: ready)
        try await socket.send(.json(update(s)))
        // The settings lock with the first audio, so make sure they took.
        try await socket.wait { v in try v["type"] == "session.updated" || ready(v) }
        sink.connected()
        try await socket.stream(audio, Handler(), sink)
    }

    @Sendable private static func ready(_ v: JSON) throws -> Bool {
        if v["type"] == "error" { throw failure(v) }
        return v["type"] == "session.created"
    }

    private static func failure(_ v: JSON) -> STTError {
        STTError(v["error"]["message"].string ?? v["error"].string ?? v["message"].string ?? "發生錯誤")
    }

    static func update(_ s: Settings) -> JSON {
        var session: JSON = [
            "audio_format": ["encoding": "pcm_s16le", "sample_rate": 16000],
            "target_streaming_delay_ms": .int(min(max(s.int("delay_ms"), 80), 1200) / 80 * 80),
        ]
        if let language = s.text("language") { session["language"] = .string(language) }
        let terms = s.list("context_bias")
        if !terms.isEmpty { session["context_bias"] = JSON(terms) }
        return ["type": "session.update", "session": session]
    }

    struct Handler: StreamHandler {
        private var phrases = Phrases()

        init() {}

        mutating func audio(_ samples: [Int16]) -> [Frame] {
            [.json(["type": "input_audio.append", "audio": .string(AudioFeed.bytes(samples).base64EncodedString())])]
        }

        mutating func end() -> [Frame] { [.json(["type": "input_audio.end"])] }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            switch v["type"].string {
            case "transcription.text.delta", "transcription.segment":
                phrases.push(v["text"].string ?? "", sink)
                sink.interim(phrases.with(""))
            case "transcription.done": return .done
            case "error": throw failure(v)
            default: break
            }
            return .more
        }

        mutating func closed(_ sink: EventSink) {
            phrases.flush(sink)
            sink.interim("")
        }
    }
}
