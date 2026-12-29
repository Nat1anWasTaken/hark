import STTCore

/// Soniox real-time API. Results come as tokens, often parts of words with
/// their own leading spaces, that are settled or not. Settled ones are sent
/// once and are held in `Phrases` until their sentence ends.
struct Soniox: STTProvider {
    let id = "soniox"
    let name = "Soniox"
    let environmentKey: String? = "SONIOX_API_KEY"

    private func hosts(_ s: Settings) -> (stream: String, api: String) {
        switch s.string("region") {
        case "eu": ("stt-rt.eu.soniox.com", "api.eu.soniox.com")
        case "jp": ("stt-rt.jp.soniox.com", "api.jp.soniox.com")
        case "in": ("stt-rt.in.soniox.com", "api.in.soniox.com")
        default: ("stt-rt.soniox.com", "api.soniox.com")
        }
    }

    func fields(_ s: Settings) -> [Field] {
        var f: [Field] = [
            .secret(),
            .select("model", "模型", "即時辨識模型。可以更新清單取得目前有的模型。", default: "stt-rt-v6", [Choice("stt-rt-v6")], custom: true, source: "models"),
            .select("region", "地區", "處理音訊的地方。選擇其他地區時，API key 也要來自該地區的專案。", default: "", [
                Choice("", "美國（預設）"), Choice("eu", "歐盟"), Choice("jp", "日本"), Choice("in", "印度"),
            ]),
            .tags("language_hints", "語言提示", "你會說的語言，例如 en, zh。Soniox 會自動偵測，句子中途切換也可以；提示只是讓它更準。", placeholder: "自動（例如 en, zh）"),
        ]
        if !s.list("language_hints").isEmpty {
            f.append(.toggle("language_hints_strict", "只辨識這些語言", "結果只會是提示裡的語言。", default: false))
        }
        return f + [
            .tags("terms", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .text("context", "情境說明", "選填。說話內容的主題、人名、術語。", placeholder: "例如 每週的工程會議"),
            .toggle("endpoint_detection", "偵測說完", "一說完就定稿，反應比較快。", default: false),
            .int("max_endpoint_delay_ms", "最長等待（ms）", "開啟「偵測說完」時，停頓最多等多久就算說完。", default: 2000, 500...3000, step: 250),
            .select("translate_to", "翻譯成", "即時顯示這個語言的翻譯，而不是原本說的話。", default: "", [Choice("", "不翻譯")] + Languages.isoCodes, custom: true),
        ]
    }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request("https://\(hosts(s).api)/v1/models", bearer: apiKey(s)))
    }

    func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice] {
        let v = try await HTTP.json(HTTP.request("https://\(hosts(s).api)/v1/models", bearer: apiKey(s)))
        return (v["models"].array ?? []).filter { $0["transcription_mode"].string == "real_time" }.compactMap { m in
            guard let id = m["id"].string else { return nil }
            guard let alias = m["aliased_model_id"].string, !alias.isEmpty else { return Choice(id) }
            return Choice(id, "\(id)（→ \(alias)）")
        }
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect("wss://\(hosts(s).stream)/transcribe-websocket", headers: ["Authorization": "Bearer \(apiKey(s))"])
        try await socket.send(.json(Self.start(s)))
        sink.connected()
        try await socket.stream(audio, Handler(translated: s.text("translate_to") != nil), sink)
    }

    static func start(_ s: Settings) -> JSON {
        var m: JSON = [
            "model": .string(s.string("model")),
            "audio_format": "pcm_s16le",
            "sample_rate": 16000,
            "num_channels": 1,
            "enable_speaker_diarization": false,
        ]
        let hints = s.list("language_hints")
        if !hints.isEmpty {
            m["language_hints"] = JSON(hints)
            if s.bool("language_hints_strict") { m["language_hints_strict"] = true }
        }
        if s.bool("endpoint_detection") {
            m["enable_endpoint_detection"] = true
            m["max_endpoint_delay_ms"] = .int(min(max(s.int("max_endpoint_delay_ms"), 500), 3000))
        }
        let terms = s.list("terms")
        if !terms.isEmpty { m["context"]["terms"] = JSON(terms) }
        if let text = s.text("context") { m["context"]["text"] = .string(text) }
        if let language = s.text("translate_to") { m["translation"] = ["type": "one_way", "target_language": .string(language)] }
        return m
    }

    struct Handler: StreamHandler {
        /// Show the translation instead of what was said.
        var translated = false
        private var phrases = Phrases()
        private(set) var finished = false

        init(translated: Bool = false) { self.translated = translated }

        // An empty text frame ends the stream; the server then sends what's
        // left and says `finished`.
        mutating func end() -> [Frame] { [.text("")] }

        /// Words that were settled but whose sentence never ended.
        mutating func closed(_ sink: EventSink) { phrases.flush(sink) }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            if let code = v["error_code"].int { throw STTError("\(v["error_message"].string ?? "發生錯誤")（\(code)）") }
            var interim = ""
            for t in v["tokens"].array ?? [] {
                let piece = t["text"].string ?? ""
                if piece == "<end>" || piece == "<fin>" {
                    phrases.flush(sink)
                    continue
                }
                let status = t["translation_status"].string ?? "none"
                if status != "none", translated == (status == "original") { continue }
                if t["is_final"].bool == true { phrases.push(piece, sink) } else { interim += piece }
            }
            sink.interim(phrases.with(interim))
            guard v["finished"].bool == true else { return .more }
            phrases.flush(sink)
            sink.interim("")
            finished = true
            return .done
        }
    }
}
