import Foundation
import STTCore

/// xAI Grok Voice Transcribe. The settings go in the URL; a result is
/// replaced by the next one until one is final.
struct XAI: STTProvider {
    let id = "xai"
    let name = "xAI"
    let environmentKey: String? = "XAI_API_KEY"

    func fields(_ s: Settings) -> [Field] {
        var f: [Field] = [
            .secret(),
            .select("model", "模型", "2.0 是最新的。", default: "grok-voice-transcribe-2.0", [
                Choice("grok-voice-transcribe-2.0", "Grok Voice Transcribe 2.0"), Choice("grok-voice-transcribe-1.0", "Grok Voice Transcribe 1.0"),
            ], custom: true),
            .select("language", "語言", "選填。模型會自動偵測，中途換語言也可以。指定後會偏向這個語言，也才能整理格式。", default: "", Languages.iso, custom: true),
        ]
        if s.text("language") != nil {
            f.append(.toggle("format", "整理格式", "把說出來的數字、金額和單位寫成數字和符號。", default: true))
        }
        return f + [
            .toggle("filler_words", "保留語助詞", "留下「呃」、「嗯」這類聲音。", default: false),
            .tags("keyterms", "專有名詞", "希望辨識得更準的詞和名字，最多 100 個，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .int("endpointing", "停頓多久算說完（ms）", "調低反應比較快，調高句子比較完整。", default: 400, 0...5000, step: 50),
            .double("smart_turn", "智慧斷句", "停頓時先判斷話是不是說完了，說完才定稿。0 是關閉，其他數字是要多有把握才算說完（0.1–1）。", default: 0, 0...1, step: 0.05),
        ]
    }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request("https://api.x.ai/v1/api-key", bearer: apiKey(s)))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect(Self.url(s), headers: ["Authorization": "Bearer \(apiKey(s))"])
        try await Self.session(socket, audio, sink)
    }

    static func url(_ s: Settings) -> String {
        var q = [
            ("model", s.string("model")),
            ("sample_rate", "16000"),
            ("encoding", "pcm"),
            ("interim_results", "true"),
            ("endpointing", String(min(max(s.int("endpointing"), 0), 5000))),
        ]
        if let language = s.text("language") {
            q.append(("language", language))
            if s.bool("format") { q.append(("format", "true")) }
        }
        if s.bool("filler_words") { q.append(("filler_words", "true")) }
        q += s.list("keyterms").prefix(100).map { ("keyterm", $0) }
        let smart = s.double("smart_turn")
        if smart > 0 { q.append(("smart_turn", String(format: "%.2f", min(smart, 1)))) }
        return HTTP.url("wss://api.x.ai/v1/stt", q)
    }

    /// Everything after connecting. The server speaks first.
    static func session(_ socket: WebSocket, _ audio: AudioFeed, _ sink: EventSink) async throws {
        try await socket.wait { v in
            if v["type"] == "error" { throw failure(v) }
            return v["type"] == "transcript.created"
        }
        sink.connected()
        try await socket.stream(audio, Handler(), sink)
    }

    private static func failure(_ v: JSON) -> STTError { STTError(v["message"].string ?? "發生錯誤") }

    struct Handler: StreamHandler {
        mutating func end() -> [Frame] { [.json(["type": "audio.done"])] }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            switch v["type"].string {
            case "transcript.partial":
                let said = (v["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if v["is_final"].bool == true {
                    sink.final(said)
                    sink.interim("")
                } else {
                    sink.interim(said)
                }
            case "transcript.done": return .done
            case "error": throw failure(v)
            default: break
            }
            return .more
        }
    }
}
