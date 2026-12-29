import Foundation
import STTCore

/// Inworld STT: a message with the settings, then audio. A result is replaced
/// by the next one until one is final.
struct Inworld: STTProvider {
    let id = "inworld"
    let name = "Inworld"
    let environmentKey: String? = "INWORLD_API_KEY"
    var endpoint = "wss://api.inworld.ai/stt/v1/transcribe:streamBidirectional"

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .select("model", "模型", "", default: "inworld/inworld-stt-1", [Choice("inworld/inworld-stt-1", "Inworld STT-1")], custom: true),
            .select("language", "語言", "", default: "", Languages.iso, custom: true),
            .tags("prompts", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .int("max_turn_silence", "停頓多久算說完（ms）", "停頓這麼久，就一定會定稿。", default: 768, 200...5000, step: 64),
        ]
    }

    private func start(_ s: Settings) async throws -> WebSocket {
        // Their site shows the key already encoded for Basic.
        let socket = try await WebSocket.connect(endpoint, headers: ["Authorization": "Basic \(apiKey(s))"])
        try await socket.send(.json(Self.config(s)))
        return socket
    }

    /// Nothing else checks a key for speech, and it's only looked at once the
    /// settings arrive: send them and end the stream at once. No complaint
    /// within 8 seconds means it works.
    func testKey(_ s: Settings) async throws {
        let socket = try await start(s)
        let limit = Task {
            try await Task.sleep(for: .seconds(8))
            socket.close()
        }
        defer {
            limit.cancel()
            socket.close()
        }
        try await socket.send(.json(["closeStream": [:]]))
        do {
            let reply = try await socket.receive()
            if let v = try? JSON(parsing: reply), let e = Self.failure(v) { throw e }
        } catch let e as ClosedError where [1000, 1005].contains(e.code) {
            // An ordinary close, theirs or ours.
        }
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await start(s)
        sink.connected()
        try await socket.stream(audio, Handler(), sink)
    }

    static func config(_ s: Settings) -> JSON {
        var c: JSON = [
            "modelId": .string(s.string("model")),
            "audioEncoding": "LINEAR16",
            "sampleRateHertz": 16000,
            "numberOfChannels": 1,
            "enableSpeakerDiarization": false,
            "inworldSttV1Config": ["maxTurnSilence": .int(min(max(s.int("max_turn_silence"), 200), 5000))],
        ]
        if let language = s.text("language") { c["language"] = .string(language) }
        let terms = s.list("prompts")
        if !terms.isEmpty { c["prompts"] = JSON(terms) }
        return ["transcribeConfig": c, "audioProtocol": "BINARY"]
    }

    private static func failure(_ v: JSON) -> STTError? {
        v["error"].isNull ? nil : STTError(v["error"]["message"].string ?? v["error"].string ?? "發生錯誤")
    }

    struct Handler: StreamHandler {
        var drainTimeout: Duration { .seconds(5) }

        init() {}

        // Only this: ending the turn first as well can bring back text that
        // nobody said. The service sends what's left and closes.
        mutating func end() -> [Frame] { [.json(["closeStream": [:]])] }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            if let e = failure(v) { throw e }
            let t = v["result"]["transcription"]
            if t.isNull { return .more }
            let said = (t["transcript"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if t["isFinal"].bool == true {
                sink.final(said)
                sink.interim("")
            } else {
                sink.interim(said)
            }
            return .more
        }
    }
}
