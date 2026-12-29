import Foundation
import STTCore

/// Gladia live v2. A POST creates the session with all its settings and
/// returns the address to stream to.
struct Gladia: STTProvider {
    let id = "gladia"
    let name = "Gladia"
    let environmentKey: String? = "GLADIA_API_KEY"

    private static let api = "https://api.gladia.io/v2/live"

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .select("model", "模型", "", default: "solaria-1", [Choice("solaria-1", "Solaria-1")], custom: true),
            .select("region", "地區", "處理音訊的地方。", default: "", [
                Choice("", "最近的地區"), Choice("us-west", "美國西部"), Choice("eu-west", "歐洲西部"),
            ]),
            .tags("languages", "語言", "只填一種就固定用那種語言；填多種或留空會自動偵測。例如 en, zh。", placeholder: "自動（例如 en, zh）"),
            .toggle("code_switching", "混用語言", "每句話都重新偵測語言。", default: false),
            .double("endpointing", "停頓多久算一句（秒）", "調低反應比較快，調高比較不會把一句話切斷。", default: 0.3, 0.05...10, step: 0.05),
            .tags("vocabulary", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .toggle("audio_enhancer", "降低雜音", "環境吵雜時，先把聲音處理乾淨再辨識。", default: false),
            .select("translate_to", "翻譯成", "即時顯示這個語言的翻譯，而不是原本說的話。", default: "", [Choice("", "不翻譯")] + Languages.isoCodes, custom: true),
        ]
    }

    private func headers(_ s: Settings) throws -> [String: String] { ["x-gladia-key": try apiKey(s)] }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request(Self.api + "?limit=1", headers: headers(s)))
    }

    /// The request that creates the session.
    func opening(_ s: Settings) throws -> URLRequest {
        try HTTP.post(HTTP.url(Self.api, s.text("region").map { [("region", $0)] } ?? []), json: Self.config(s), headers: headers(s))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        guard let url = try await HTTP.json(opening(s))["url"].string else { throw STTError("Gladia 沒有給連線的網址。") }
        // The address carries its own token.
        let socket = try await WebSocket.connect(url)
        sink.connected()
        try await socket.stream(audio, Handler(translated: s.text("translate_to") != nil), sink)
    }

    static func config(_ s: Settings) -> JSON {
        var c: JSON = [
            "encoding": "wav/pcm",
            "sample_rate": 16000,
            "bit_depth": 16,
            "channels": 1,
            "model": .string(s.string("model")),
            "language_config": ["languages": JSON(s.list("languages")), "code_switching": .bool(s.bool("code_switching"))],
            "endpointing": .double(min(max(s.double("endpointing"), 0.01), 10)),
            "messages_config": ["receive_partial_transcripts": true, "receive_final_transcripts": true, "receive_errors": true],
        ]
        if s.bool("audio_enhancer") { c["pre_processing"] = ["audio_enhancer": true] }
        let terms = s.list("vocabulary")
        if !terms.isEmpty {
            c["realtime_processing"]["custom_vocabulary"] = true
            c["realtime_processing"]["custom_vocabulary_config"] = ["vocabulary": JSON(terms)]
        }
        if let language = s.text("translate_to") {
            c["realtime_processing"]["translation"] = true
            c["realtime_processing"]["translation_config"] = ["target_languages": [.string(language)], "match_original_utterances": true]
            c["messages_config"]["receive_realtime_processing_events"] = true
        }
        return c
    }

    struct Handler: StreamHandler {
        /// Show the translation instead of what was said.
        var translated = false
        private(set) var finished = false

        init(translated: Bool = false) { self.translated = translated }

        mutating func end() -> [Frame] { [.json(["type": "stop_recording"])] }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            // The session goes on after these.
            if v["error"].object != nil { sink.warning("Gladia：\(v["error"]["message"].string ?? "發生錯誤")") }
            let d = v["data"]
            func said(_ u: JSON) -> String { (u["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            switch v["type"].string {
            // Only settled text is translated, so what's still being worked
            // out shows what was said.
            case "transcript" where d["is_final"].bool != true: sink.interim(said(d["utterance"]))
            case "transcript" where !translated:
                sink.final(said(d["utterance"]))
                sink.interim("")
            case "translation" where translated:
                sink.final(said(d["translated_utterance"]))
                sink.interim("")
            case "end_session":
                finished = true
                return .done
            default: break
            }
            return .more
        }
    }
}
