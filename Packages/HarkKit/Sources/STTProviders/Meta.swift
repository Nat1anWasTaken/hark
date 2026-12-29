import Foundation
import STTCore

/// Meta Muse Voice Transcribe. The key goes in the first message (a header is
/// ignored), then audio. The model finds the turns and settles each one with
/// `speechComplete`.
struct Meta: STTProvider {
    let id = "meta"
    let name = "Meta"
    let environmentKey: String? = "META_API_KEY"
    var endpoint = "wss://api.meta.ai/v1/asr/realtime"

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .select("model", "模型", "一次連線最長一小時，到時會自動重新連線。", default: "muse-voice-transcribe-1.0", [
                Choice("muse-voice-transcribe-1.0", "Muse Voice Transcribe 1.0"),
            ], custom: true),
            .tags("language_bias", "語言提示", "選填。你會說的語言，要寫英文名稱，例如 English, Mandarin Chinese。留空就自動偵測。", placeholder: "例如 English, Mandarin Chinese"),
            .tags("keywords", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
        ]
    }

    /// The reply to the first message says whether the key and the settings
    /// were accepted.
    private func start(_ s: Settings) async throws -> WebSocket {
        let first = try Self.handshake(s, key: apiKey(s))
        let socket = try await WebSocket.connect(endpoint)
        try await socket.send(.json(first))
        try await socket.wait(for: Self.accepted)
        return socket
    }

    func testKey(_ s: Settings) async throws {
        let socket = try await start(s)
        try? await socket.send(.json(["type": "endStream"]))
        socket.close()
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await start(s)
        sink.connected()
        try await socket.stream(audio, Handler(), sink)
    }

    static func handshake(_ s: Settings, key: String) -> JSON {
        var h: JSON = [
            "authorization": ["accessToken": .string("Bearer \(key)")],
            "audioEncoding": "PCM_16KHZ",
            "model": .string(s.string("model")),
            // The other mode labels speakers.
            "mode": "ENDPOINTING",
            "partialMode": "CUMULATIVE",
        ]
        let languages = s.list("language_bias"), terms = s.list("keywords")
        if !languages.isEmpty { h["languageBias"] = JSON(languages) }
        if !terms.isEmpty { h["keywords"] = JSON(terms) }
        return h
    }

    /// A refusal has a `sessionId` too, so look for an error first.
    @Sendable static func accepted(_ v: JSON) throws -> Bool {
        if v["type"] == "error" || v["sessionId"].isNull { throw STTError("連線被拒絕：\(v["message"].string ?? v.text)") }
        return true
    }

    struct Handler: StreamHandler {
        // The server finishes the last turn and closes the connection.
        mutating func end() -> [Frame] { [.json(["type": "endStream"])] }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            let said = (v["transcript"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch v["type"].string {
            case "transcript" where !said.isEmpty: sink.interim(said)
            case "speechComplete":
                sink.final(said)
                sink.interim("")
            case "error": sink.warning("Meta：\(v["message"].string ?? "發生錯誤")")
            default: break
            }
            return .more
        }
    }
}
