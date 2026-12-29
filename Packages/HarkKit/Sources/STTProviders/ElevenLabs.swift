import Foundation
import STTCore

/// ElevenLabs Scribe real-time. Audio goes as base64 in JSON; the server
/// settles a segment at each pause or predicted end of turn.
struct ElevenLabs: STTProvider {
    let id = "elevenlabs"
    let name = "ElevenLabs"
    let environmentKey: String? = "ELEVENLABS_API_KEY"

    private static func isV3(_ s: Settings) -> Bool { s.string("model").hasPrefix("scribe_v3") }

    private static func host(_ s: Settings) -> String {
        switch s.string("region") {
        case "us": "api.us.elevenlabs.io"
        case "eu": "api.eu.residency.elevenlabs.io"
        case "in": "api.in.residency.elevenlabs.io"
        case "sg": "api.sg.residency.elevenlabs.io"
        default: "api.elevenlabs.io"
        }
    }

    func fields(_ s: Settings) -> [Field] {
        let v3 = Self.isV3(s)
        var f: [Field] = [
            .secret(),
            .select("model", "模型", "Scribe v3 Live 還能預測你什麼時候說完，也聽得懂句子中途換語言。", default: "scribe_v3_live", [
                Choice("scribe_v3_live", "Scribe v3 Live"), Choice("scribe_v2_realtime", "Scribe v2 Realtime"),
            ], custom: true),
            .select("region", "地區", "資料存放的地方。選歐盟、印度或新加坡時，帳號也要屬於該地區。", default: "", [
                Choice("", "全球（預設）"), Choice("us", "美國"), Choice("eu", "歐盟"), Choice("in", "印度"), Choice("sg", "新加坡"),
            ]),
            .select("language", "語言", "會混著說好幾種語言時，請用自動偵測。", default: "", Languages.iso, custom: true),
        ]
        if v3 { f.append(.toggle("multilang", "混用語言", "句子中途換語言也聽得懂。", default: false)) }
        return f + [
            .select("commit_strategy", "什麼時候定稿", "", default: "vad", [Choice("vad", "停頓時")] + (v3 ? [Choice("turn_prediction", "預測你說完時")] : [])),
            .double("vad_silence_secs", "停頓多久算一段（秒）", "選擇在停頓時定稿才有作用。", default: 1.5, 0.2...3, step: 0.1),
            .tags("keyterms", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開，最多 100 個。", placeholder: "例如 Kubernetes, Nathan"),
            .toggle("no_verbatim", "去掉語助詞", "去掉 uh、um，以及說到一半重來的部分。", default: false),
            .text("previous_text", "情境說明", "選填。簡短說明要談什麼，最多 50 個字。", placeholder: "例如 每週的工程會議"),
        ]
    }

    func normalize(_ s: inout Settings) {
        if !Self.isV3(s), s["commit_strategy"] == "turn_prediction" { s["commit_strategy"] = "vad" }
    }

    private func headers(_ s: Settings) throws -> [String: String] { ["xi-api-key": try apiKey(s)] }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request("https://\(Self.host(s))/v1/user", headers: headers(s)))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect(Self.url(s), headers: headers(s))
        sink.connected()
        try await socket.stream(audio, Handler(context: s.text("previous_text")), sink)
    }

    static func url(_ s: Settings) -> String {
        let commit = s.string("commit_strategy")
        var q = [("model_id", s.string("model")), ("audio_format", "pcm_16000"), ("commit_strategy", commit)]
        if commit == "vad" { q.append(("vad_silence_threshold_secs", String(format: "%.2f", min(max(s.double("vad_silence_secs"), 0.2), 3)))) }
        if let language = s.text("language") { q.append(("language_code", language)) }
        if isV3(s), s.bool("multilang") { q.append(("multilang_mode", "true")) }
        if s.bool("no_verbatim") { q.append(("no_verbatim", "true")) }
        q += s.list("keyterms").prefix(100).map { ("keyterms", $0) }
        return HTTP.url("wss://\(host(s))/v1/speech-to-text/realtime", q)
    }

    struct Handler: StreamHandler {
        /// Goes with the first audio only; later the service refuses it.
        private var context: String?
        private var closing = false
        /// A segment was settled since the audio ended. It may be one that a
        /// pause ended just before, so the last one can still follow.
        private var settled = false
        var quietPeriod: Duration? { settled ? .milliseconds(900) : nil }

        init(context: String? = nil) { self.context = context.map { String($0.unicodeScalars.prefix(50)) } }

        var drainTimeout: Duration { .seconds(6) }

        private func chunk(_ samples: [Int16], commit: Bool) -> JSON {
            [
                "message_type": "input_audio_chunk", "audio_base_64": .string(AudioFeed.bytes(samples).base64EncodedString()),
                "commit": .bool(commit), "sample_rate": 16000,
            ]
        }

        mutating func audio(_ samples: [Int16]) -> [Frame] {
            var m = chunk(samples, commit: false)
            if let context { m["previous_text"] = .string(context) }
            context = nil
            return [.json(m)]
        }

        mutating func end() -> [Frame] {
            closing = true
            return [.json(chunk([], commit: true))]
        }

        /// Errors whose names don't end in "error".
        private static let errors: Set = [
            "quota_exceeded", "rate_limited", "queue_overflow", "resource_exhausted", "session_time_limit_exceeded",
            "unaccepted_terms", "invalid_request", "chunk_size_exceeded", "insufficient_audio_activity",
        ]

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            let type = v["message_type"].string ?? ""
            switch type {
            case "partial_transcript": sink.interim((v["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            case "committed_transcript":
                sink.final(v["text"].string ?? "")
                sink.interim("")
                settled = closing
            // Too little was said since the last segment for another one.
            case "commit_throttled" where closing: settled = true
            case "warning", "commit_throttled": sink.info("ElevenLabs：\(v["warning"].string ?? v["error"].string ?? "有狀況")")
            case _ where type.hasSuffix("error") || !v["error"].isNull || Self.errors.contains(type):
                throw STTError(v["error"].string ?? "發生錯誤（\(type)）")
            default: break
            }
            return .more
        }
    }
}
