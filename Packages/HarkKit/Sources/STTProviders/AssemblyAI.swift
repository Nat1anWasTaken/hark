import Foundation
import STTCore

/// AssemblyAI streaming. Everything is set in the URL; each turn is repeated
/// as it grows and settled once it ends.
struct AssemblyAI: STTProvider {
    let id = "assemblyai"
    let name = "AssemblyAI"
    let environmentKey: String? = "ASSEMBLYAI_API_KEY"

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .select("speech_model", "模型", "一般聽寫建議用 STT 3.7 Realtime。", default: "assemblyai-stt-3-7-realtime", [
                Choice("assemblyai-stt-3-7-realtime", "STT 3.7 Realtime"),
                Choice("assemblyai-stt-3-7-realtime-agent", "STT 3.7 Realtime Agent"),
                Choice("universal-3-6-pro", "Universal 3.6 Pro"),
            ], custom: true),
            .select("region", "地區", "處理音訊的地方。資料必須留在某個地區時才需要指定。", default: "global", [
                Choice("global", "最近的地區"), Choice("us", "美國"), Choice("eu", "歐盟"),
            ]),
            .tags(
                "language_codes", "語言",
                "選填。你會說的語言；留空會自動偵測。可以填 en zh yue ja ko es fr de it pt nl ru ro tr ar he fa hi mr ur vi sv no nn da fi et ca gl af xh zu。",
                placeholder: "自動（例如 en, zh）"
            ),
            .select("mode", "怎麼判斷說完", "", default: "", [
                Choice("", "服務的預設"), Choice("balanced", "平衡"), Choice("max_accuracy", "準確優先"), Choice("min_latency", "速度優先"),
            ]),
            .int("max_turn_silence", "最長等待（ms）", "安靜這麼久，就一定算說完。0 是由「怎麼判斷說完」決定。", default: 0, 0...10000, step: 160),
            .tags("keyterms", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開，最多 100 個。", placeholder: "例如 Kubernetes, Nathan"),
            .text("prompt", "情境說明", "選填。說話內容的背景，不是給模型的指令。", placeholder: "例如 每週的工程會議"),
            .toggle("filter_profanity", "遮蔽髒話", "", default: false),
        ]
    }

    func testKey(_ s: Settings) async throws {
        let headers = ["Authorization": try apiKey(s)]
        do {
            try await HTTP.send(HTTP.post("https://token.assemblyai.com/v1/token", json: ["product": "streaming", "expires_in_seconds": 60], headers: headers))
        } catch let e as StatusError where e.status == 404 || e.status == 405 {
            // The older address for the same thing.
            try await HTTP.send(HTTP.request("https://streaming.assemblyai.com/v3/token?expires_in_seconds=60", headers: headers))
        }
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect(Self.url(s), headers: ["Authorization": apiKey(s)])
        sink.connected()
        try await socket.stream(audio, Handler(), sink)
    }

    static func url(_ s: Settings) -> String {
        let host = switch s.string("region") {
        case "us": "streaming.us.assemblyai.com"
        case "eu": "streaming.eu.assemblyai.com"
        default: "streaming.assemblyai.com"
        }
        var q = [("sample_rate", "16000"), ("encoding", "pcm_s16le"), ("speech_model", s.string("speech_model"))]
        // Lists go as JSON.
        let languages = s.list("language_codes")
        if !languages.isEmpty { q.append(("language_codes", JSON(languages).text)) }
        if let mode = s.text("mode") { q.append(("mode", mode)) }
        let silence = s.int("max_turn_silence")
        if silence > 0 { q.append(("max_turn_silence", "\(silence)")) }
        let terms = s.list("keyterms")
        if !terms.isEmpty { q.append(("keyterms_prompt", JSON(terms).text)) }
        if let prompt = s.text("prompt") { q.append(("prompt", prompt)) }
        if s.bool("filter_profanity") { q.append(("filter_profanity", "true")) }
        return HTTP.url("wss://\(host)/v3/ws", q)
    }

    struct Handler: StreamHandler {
        /// Audio goes in frames of 100 ms; the service wants 50 to 1000.
        private var held: [Int16] = []
        private(set) var finished = false

        mutating func audio(_ samples: [Int16]) -> [Frame] {
            held += samples
            guard held.count >= 1600 else { return [] }
            defer { held = [] }
            return [.pcm(held)]
        }

        mutating func end() -> [Frame] {
            defer { held = [] }
            // Under 20 ms isn't worth sending.
            return (held.count >= 320 ? [.pcm(held)] : []) + [.json(["type": "Terminate"])]
        }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            switch v["type"].string {
            case "Turn":
                let transcript = v["transcript"].string ?? ""
                if v["end_of_turn"].bool == true {
                    sink.final(transcript.contains { !$0.isWhitespace } ? transcript : v["utterance"].string ?? "")
                    sink.interim("")
                } else {
                    // The transcript only has settled words; the list has all.
                    var words = Joiner()
                    for w in v["words"].array ?? [] { words.add(w["text"].string ?? "") }
                    sink.interim(words.text.isEmpty ? transcript.trimmingCharacters(in: .whitespacesAndNewlines) : words.text)
                }
            case "Termination":
                finished = true
                return .done
            case "Error", "error": throw STTError(v["error"].string ?? v["message"].string ?? "發生錯誤。")
            default: break
            }
            return .more
        }
    }
}
