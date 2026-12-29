import Foundation
import STTCore

/// Deepgram's two streaming protocols: Nova reports phrases on /v1, Flux
/// reports whole turns on /v2.
struct Deepgram: STTProvider {
    let id = "deepgram"
    let name = "Deepgram"
    let environmentKey: String? = "DEEPGRAM_API_KEY"

    private static func isFlux(_ model: String) -> Bool { model.hasPrefix("flux") }
    private static func isNova3(_ model: String) -> Bool { model.hasPrefix("nova-3") }

    private static func languages(_ model: String) -> [Choice] {
        if model.hasPrefix("nova-3-medical") { return Languages.deepgramNova3Medical }
        if model == "nova-2" || model == "nova-2-general" { return Languages.deepgramNova2 }
        return model.hasPrefix("nova-2-") ? Languages.englishOnly : Languages.deepgramNova3
    }

    private static func defaultLanguage(_ model: String) -> String { isNova3(model) ? "multi" : "en" }

    private static func host(_ s: Settings) -> String {
        switch s.string("region") {
        case "us": "api.us.deepgram.com"
        case "eu": "api.eu.deepgram.com"
        default: "api.deepgram.com"
        }
    }

    func fields(_ s: Settings) -> [Field] {
        let model = s.text("model") ?? "nova-3"
        var f: [Field] = [
            .secret(),
            .select("model", "模型", "Nova-3 最準。Flux 會等你說完一整段才定稿。Nova-2 的各種專用版只聽得懂英文。", default: "nova-3", [
                Choice("nova-3", "Nova-3（通用）"), Choice("nova-3-medical", "Nova-3 Medical（醫療）"),
                Choice("flux-general-multi", "Flux（多語）"), Choice("flux-general-en", "Flux（英文）"),
                Choice("nova-2", "Nova-2（通用）"), Choice("nova-2-meeting", "Nova-2 Meeting（會議）"),
                Choice("nova-2-phonecall", "Nova-2 Phone Call（電話）"), Choice("nova-2-finance", "Nova-2 Finance（金融）"),
                Choice("nova-2-conversationalai", "Nova-2 Conversational AI（與 AI 對話）"),
                Choice("nova-2-video", "Nova-2 Video（影片）"), Choice("nova-2-medical", "Nova-2 Medical（醫療）"),
            ], custom: true),
            .select("region", "地區", "處理音訊的地方。資料必須留在某個地區時才需要選。", default: "", [
                Choice("", "預設"), Choice("us", "美國"), Choice("eu", "歐盟"),
            ]),
        ]
        let keyterms = Field.tags("keyterms", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan")
        if Self.isFlux(model) {
            if model == "flux-general-multi" {
                f.append(.tags("language_hints", "語言提示", "選填。你會說的語言，例如 en, es。", placeholder: "例如 en, es"))
            }
            return f + [
                keyterms,
                .double("eot_threshold", "多確定才算說完", "調低會比較快定稿，調高比較不會把一句話切斷。", default: 0.7, 0.5...1, step: 0.05),
                .int("eot_timeout_ms", "最長等待（ms）", "安靜這麼久，就一定算說完。", default: 5000, 500...60000, step: 500),
            ]
        }
        f.append(.select("language", "語言", "選「多語」時，句子中途換語言也聽得懂。", default: Self.defaultLanguage(model), Self.languages(model), custom: true))
        if Self.isNova3(model), s.string("language") == "multi" {
            f.append(.tags("language_hints", "語言提示", "選填。你會說的語言，例如 en, zh-TW，可以讓多語辨識更準。", placeholder: "例如 en, ja"))
        }
        return f + [
            .toggle("smart_format", "自動整理格式", "把數字、日期、金額等寫成好讀的樣子。", default: true),
            .toggle("punctuate", "標點符號", "加上標點符號和英文大小寫。", default: true),
            .toggle("filler_words", "保留語助詞", "保留 uh、um 這類停頓時發出的聲音。", default: false),
            .toggle("profanity_filter", "遮蔽髒話", "用星號取代髒話。", default: false),
            .int("endpointing", "停頓多久算一句（ms）", "調低反應比較快，調高比較不會把一句話切斷。", default: 300, 10...5000, step: 50),
            .int("utterance_end_ms", "字與字隔多久算說完（ms）", "0 是關閉，其他值要在 1000 到 5000 之間。", default: 1000, 0...5000, step: 500),
            Self.isNova3(model) ? keyterms : .tags("keywords", "專有名詞", "希望辨識得更準的詞，用逗號分開。後面可以加上強度，例如 Kubernetes:2。", placeholder: "例如 Kubernetes:2"),
        ]
    }

    /// A listed language that the new model doesn't have becomes the model's
    /// default; one typed by hand is left alone.
    func normalize(_ s: inout Settings) {
        let model = s.string("model"), language = s.string("language")
        let listed = { (l: [Choice]) in l.contains { $0.value == language } }
        if listed(Languages.deepgramNova3) || listed(Languages.deepgramNova2), !listed(Self.languages(model)) {
            s["language"] = .string(Self.defaultLanguage(model))
        }
    }

    private func headers(_ s: Settings) throws -> [String: String] { ["Authorization": "Token \(try apiKey(s))"] }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request("https://\(Self.host(s))/v1/projects", headers: headers(s)))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect(Self.url(s), headers: headers(s))
        sink.connected()
        if Self.isFlux(s.string("model")) {
            try await socket.stream(audio, Flux(), sink)
        } else {
            try await socket.stream(audio, Nova(), sink)
        }
    }

    static func url(_ s: Settings) -> String {
        let model = s.string("model")
        var q = [("model", model), ("encoding", "linear16"), ("sample_rate", "16000")]
        func add(_ name: String, _ values: [String]) { q += values.map { (name, $0) } }
        if isFlux(model) {
            add("eot_threshold", [String(format: "%.2f", min(max(s.double("eot_threshold"), 0.5), 1))])
            add("eot_timeout_ms", ["\(min(max(s.int("eot_timeout_ms"), 500), 60000))"])
            if model == "flux-general-multi" { add("language_hint", s.list("language_hints")) }
            add("keyterm", s.list("keyterms"))
            return HTTP.url("wss://\(host(s))/v2/listen", q)
        }
        q += [("channels", "1"), ("interim_results", "true")]
        let language = s.text("language")
        if let language { add("language", [language]) }
        if isNova3(model), language == "multi" { add("language_hint", s.list("language_hints")) }
        for key in ["smart_format", "punctuate", "filler_words", "profanity_filter"] where s.bool(key) { add(key, ["true"]) }
        add("endpointing", ["\(min(max(s.int("endpointing"), 10), 5000))"])
        let end = s.int("utterance_end_ms")
        if end > 0 { add("utterance_end_ms", ["\(min(max(end, 1000), 5000))"]) }
        if isNova3(model) { add("keyterm", s.list("keyterms")) } else { add("keywords", s.list("keywords")) }
        return HTTP.url("wss://\(host(s))/v1/listen", q)
    }

    struct Nova: StreamHandler {
        var drainTimeout: Duration { .seconds(6) }

        mutating func end() -> [Frame] { [.json(["type": "CloseStream"])] }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            switch v["type"].string {
            case "Results":
                let said = (v["channel"]["alternatives"][0]["transcript"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if v["is_final"].bool == true {
                    sink.final(said)
                    sink.interim("")
                } else {
                    sink.interim(said)
                }
            case "Error": throw STTError(v["description"].string ?? "發生錯誤。")
            default: break
            }
            return .more
        }
    }

    struct Flux: StreamHandler {
        /// Text of the turn that hasn't ended.
        private var turn: String?
        private var closing = false

        // No `finished`: a short last sentence may not have shown up at all
        // yet. The server closes once everything is out.
        var drainTimeout: Duration { .seconds(5) }

        // CloseStream alone drops the open turn; ending it first keeps it.
        mutating func end() -> [Frame] {
            closing = true
            return [.json(["type": "ForceEndTurn"]), .json(["type": "CloseStream"])]
        }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            switch v["type"].string {
            case "TurnInfo":
                let said = (v["transcript"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if v["event"] == "EndOfTurn" {
                    turn = nil
                    sink.final(said)
                    sink.interim("")
                } else if !said.isEmpty {
                    turn = said
                    sink.interim(said)
                }
            case "Error": throw STTError((v["description"].string ?? "發生錯誤") + (v["code"].string.map { "（\($0)）" } ?? ""))
            // Ending a turn when none was open is how a pause at the end looks.
            case "Warning" where closing && v["code"] == "FORCE_END_TURN_NO_ACTIVE_TURN": break
            case "Warning": sink.info("Deepgram：\(v["description"].string ?? "有狀況")")
            default: break
            }
            return .more
        }

        mutating func closed(_ sink: EventSink) {
            if let turn { sink.final(turn) }
            turn = nil
        }
    }
}
