import Foundation
import STTCore

/// OpenAI's realtime transcription. Audio is committed in turns, by the
/// server when it hears a pause or by us when the model can't, and each
/// commit becomes an item whose text arrives on its own.
struct OpenAI: STTProvider {
    let id = "openai"
    let name = "OpenAI"
    let environmentKey: String? = "OPENAI_API_KEY"
    let sampleRate = 24_000
    var endpoint = "wss://api.openai.com/v1/realtime?intent=transcription"

    private static let live = "gpt-live-transcribe"

    private static func takesPrompt(_ model: String) -> Bool { model != "gpt-realtime-whisper" }
    private static func takesKeywords(_ model: String) -> Bool { [live, "gpt-transcribe"].contains(model) }

    enum Turns { case local, silence, semantic }

    static func turns(_ s: Settings) -> Turns {
        // These refuse a session where the server finds the pauses.
        if [live, "gpt-realtime-whisper", "gpt-transcribe"].contains(s.string("model")) { return .local }
        return switch s.string("turn_detection") {
        case "client": .local
        case "semantic_vad": .semantic
        default: .silence
        }
    }

    func fields(_ s: Settings) -> [Field] {
        let model = s.string("model")
        var f: [Field] = [
            .secret(),
            .select("model", "模型", "建議用 GPT Live Transcribe。GPT-4o 系列和 Whisper 會在 2027 年 2 月停用。", default: Self.live, [
                Choice(Self.live, "GPT Live Transcribe"),
                Choice("gpt-transcribe", "GPT Transcribe"),
                Choice("gpt-realtime-whisper", "GPT Realtime Whisper"),
                Choice("gpt-4o-transcribe", "GPT-4o Transcribe（即將停用）"),
                Choice("gpt-4o-mini-transcribe", "GPT-4o mini Transcribe（即將停用）"),
                Choice("whisper-1", "Whisper（即將停用）"),
            ], custom: true),
            .select("language", "語言", "指定你說的語言會更準，也更快。", default: "", Languages.iso, custom: true),
        ]
        if Self.takesPrompt(model) {
            f.append(.text("prompt", "提示", "選填。給模型的背景或用詞。", placeholder: "例如 人名：Nathan、Kubernetes"))
        }
        if Self.takesKeywords(model) {
            f.append(.tags("keywords", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"))
        }
        if model == Self.live {
            f.append(.select("delay", "延遲", "文字比聲音慢多少。慢一點，模型能多聽一些再決定，會更準。", default: "medium", [
                Choice("minimal", "最短"), Choice("low", "短"), Choice("medium", "中"), Choice("high", "長"), Choice("xhigh", "最長"),
            ]))
        }
        return f + [
            .select("turn_detection", "斷句方式", "怎麼把說的話分成一段一段。有些模型只能由這台 Mac 斷句。", default: "auto", [
                Choice("auto", "自動"), Choice("server_vad", "OpenAI 依停頓判斷"), Choice("semantic_vad", "OpenAI 依語意判斷"),
                Choice("client", "這台 Mac 依停頓判斷"),
            ]),
            .int("silence_ms", "停頓多久算一段（ms）", "依停頓斷句時使用。", default: 500, 200...3000, step: 100),
            .select("noise_reduction", "降噪", "戴耳機麥克風選「近距離」；用筆電或會議室的麥克風選「遠距離」。", default: "off", [
                Choice("off", "關閉"), Choice("near_field", "近距離"), Choice("far_field", "遠距離"),
            ]),
        ]
    }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request("https://api.openai.com/v1/models", bearer: apiKey(s)))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect(endpoint, headers: ["Authorization": "Bearer \(apiKey(s))"])
        try await socket.send(.json(session(s)))
        sink.connected()
        let chunker = Self.turns(s) == .local ? Chunker(rate: sampleRate, threshold: -45, silenceMs: max(s.int("silence_ms"), 200), maxSeconds: 15) : nil
        try await socket.stream(audio, Handler(chunker: chunker), sink)
    }

    func session(_ s: Settings) -> JSON {
        let model = s.string("model")
        var t: JSON = ["model": .string(model)]
        if let language = s.text("language") {
            if model == Self.live { t["languages"] = [.string(language)] } else { t["language"] = .string(language) }
        }
        if Self.takesPrompt(model), let prompt = s.text("prompt") { t["prompt"] = .string(prompt) }
        let keywords = s.list("keywords")
        if Self.takesKeywords(model), !keywords.isEmpty { t["keywords"] = JSON(keywords) }
        if model == Self.live, let delay = s.text("delay") { t["delay"] = .string(delay) }

        let turns: JSON = switch Self.turns(s) {
        case .local: .null
        case .silence: [
            "type": "server_vad", "threshold": 0.5, "prefix_padding_ms": 300,
            "silence_duration_ms": .int(min(max(s.int("silence_ms"), 200), 3000)),
        ]
        case .semantic: ["type": "semantic_vad", "eagerness": "auto"]
        }
        let noise = s.string("noise_reduction")
        return ["type": "session.update", "session": ["type": "transcription", "audio": ["input": [
            "format": ["type": "audio/pcm", "rate": .int(sampleRate)],
            "transcription": t,
            "turn_detection": turns,
            "noise_reduction": ["near_field", "far_field"].contains(noise) ? ["type": .string(noise)] : .null,
        ]]]]
    }

    struct Handler: StreamHandler {
        /// Finds the pauses when the server doesn't.
        private var chunker: Chunker?
        /// What hasn't completed, in the order it appeared.
        private var items: [(id: String, text: String, isDone: Bool)] = []
        /// Commits the server hasn't answered yet.
        private var commits = 0
        private var closing = false

        init(chunker: Chunker? = nil) { self.chunker = chunker }

        var finished: Bool { closing && commits == 0 && items.isEmpty }
        var drainTimeout: Duration { .seconds(10) }

        mutating func audio(_ samples: [Int16]) -> [Frame] {
            let append = Frame.json(["type": "input_audio_buffer.append", "audio": .string(AudioFeed.bytes(samples).base64EncodedString())])
            return chunker?.push(samples) == nil ? [append] : [append, commit()]
        }

        mutating func end() -> [Frame] {
            closing = true
            // When the server finds the pauses, it may still wait for one:
            // commit what's left so the last words come back.
            if chunker != nil, chunker?.flush() == nil { return [] }
            return [commit()]
        }

        private mutating func commit() -> Frame {
            commits += 1
            return .json(["type": "input_audio_buffer.commit"])
        }

        private mutating func item(_ id: String) -> Int {
            if let i = items.firstIndex(where: { $0.id == id }) { return i }
            items.append((id, "", false))
            return items.count - 1
        }

        private var interim: String {
            var j = Joiner()
            for i in items { j.add(i.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return j.text
        }

        /// Pieces can complete in any order; they're settled in the order they
        /// were said.
        private mutating func settle(_ sink: EventSink) {
            while let first = items.first, first.isDone {
                items.removeFirst()
                sink.final(first.text)
            }
            sink.interim(interim)
        }

        mutating func closed(_ sink: EventSink) {
            sink.final(interim)
            sink.interim("")
        }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text), id = v["item_id"].string ?? ""
            switch v["type"].string {
            case "input_audio_buffer.speech_started": _ = item(id)
            case "input_audio_buffer.committed":
                _ = item(id)
                commits = max(commits - 1, 0)
            case "conversation.item.input_audio_transcription.delta":
                items[item(id)].text += v["delta"].string ?? ""
                sink.interim(interim)
            case "conversation.item.input_audio_transcription.completed":
                let i = item(id)
                items[i].text = v["transcript"].string ?? ""
                items[i].isDone = true
                settle(sink)
            case "conversation.item.input_audio_transcription.failed":
                items.removeAll { $0.id == id }
                settle(sink)
                sink.warning("OpenAI：\(v["error"]["message"].string ?? "有一段沒有辨識成功。")")
            case "error":
                let e = v["error"], code = e["code"].string ?? "", message = e["message"].string ?? "發生錯誤"
                if code == "input_audio_buffer_commit_empty" {
                    commits = max(commits - 1, 0)
                } else if ["invalid_api_key", "model_not_found", "unsupported_model"].contains(code) || e["param"].string?.hasPrefix("session") == true {
                    // Nothing works without the key, the model and the session's settings.
                    throw STTError(message)
                } else {
                    sink.warning("OpenAI：\(message)")
                }
            default: break
            }
            return .more
        }
    }
}
