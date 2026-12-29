import STTCore

/// Speechmatics real-time API. Settled text comes as words and punctuation
/// marks, put together with the language's own word delimiter.
struct Speechmatics: STTProvider {
    let id = "speechmatics"
    let name = "Speechmatics"
    let environmentKey: String? = "SPEECHMATICS_API_KEY"

    private static func isMultilingual(_ s: Settings) -> Bool { ["melia-1", "oak-1"].contains(s.string("model")) }

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .select("region", "地區", "處理音訊的地方。", default: "eu", [
                Choice("eu", "歐洲"), Choice("us", "美國"), Choice("au", "澳洲"), Choice("global", "最近的地區"),
            ]),
            .select("model", "模型", "Enhanced 最準。Melia 和 Oak 聽得懂多種語言。", default: "enhanced", [
                Choice("enhanced", "Enhanced"), Choice("standard", "Standard"), Choice("melia-1", "Melia 1（多語）"), Choice("oak-1", "Oak 1（多語）"),
            ], custom: true),
            Self.isMultilingual(s)
                ? .tags("language_hints", "語言提示", "選填。你會說的語言，例如 en, cmn。", placeholder: "自動")
                : .select("language", "語言", "列出兩種以上語言的選項，可以混著說。", default: "en", Languages.speechmatics, custom: true),
            .double("max_delay", "最長等待（秒）", "一個字最多等多久才定稿。調低反應比較快，調高比較準。", default: 1, 0.7...4, step: 0.1),
            .tags("additional_vocab", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .toggle("enable_entities", "整理數字", "把數字、日期、金額寫成慣用的樣子。", default: true),
        ]
    }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request("https://eu1.asr.api.speechmatics.com/v2/jobs/?limit=1", bearer: apiKey(s)))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let url = "wss://\(s.text("region") ?? "eu").rt.speechmatics.com/v2"
        try await run(on: WebSocket.connect(url, headers: ["Authorization": "Bearer \(apiKey(s))"]), s, audio, sink)
    }

    func run(on socket: WebSocket, _ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        try await socket.send(.json(Self.start(s)))
        // It takes no audio before it says so.
        let started = try await socket.wait { v in
            if v["message"] == "Error" { throw STTError(v["reason"].string ?? "無法開始辨識。") }
            return v["message"] == "RecognitionStarted"
        }
        sink.connected()
        try await socket.stream(audio, Handler(delimiter: started["language_pack_info"]["word_delimiter"].string ?? " "), sink)
    }

    static func start(_ s: Settings) -> JSON {
        var c: JSON = [
            "model": .string(s.string("model")),
            "enable_partials": true,
            "max_delay": .double(min(max(s.double("max_delay"), 0.7), 4)),
            "enable_entities": .bool(s.bool("enable_entities")),
        ]
        let language = s.text("language") ?? "en", bilingual = "-bilingual-en"
        if isMultilingual(s) {
            c["language"] = "multi"
            let hints = s.list("language_hints")
            if !hints.isEmpty { c["language_hints"] = JSON(hints) }
        } else if language.hasSuffix(bilingual) {
            c["language"] = .string(String(language.dropLast(bilingual.count)))
            c["domain"] = "bilingual-en"
        } else {
            c["language"] = .string(language)
        }
        let terms = s.list("additional_vocab")
        if !terms.isEmpty { c["additional_vocab"] = JSON(terms) }
        return [
            "message": "StartRecognition",
            "audio_format": ["type": "raw", "encoding": "pcm_s16le", "sample_rate": 16000],
            "transcription_config": c,
        ]
    }

    struct Handler: StreamHandler {
        /// What goes between words: nothing in Chinese, for example.
        var delimiter = " "
        /// Audio frames sent, which the end message has to state.
        private var sent = 0
        private(set) var finished = false

        init(delimiter: String = " ") { self.delimiter = delimiter }

        mutating func audio(_ samples: [Int16]) -> [Frame] {
            sent += 1
            return [.pcm(samples)]
        }

        mutating func end() -> [Frame] { [.json(["message": "EndOfStream", "last_seq_no": .int(sent)])] }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            switch v["message"].string {
            case "AddPartialTranscript": sink.interim(said(v))
            case "AddTranscript":
                sink.final(said(v))
                sink.interim("")
            case "EndOfTranscript":
                finished = true
                return .done
            case "Warning": sink.info("Speechmatics：\(v["reason"].string ?? "有狀況")")
            case "Error": throw STTError((v["reason"].string ?? "發生錯誤") + (v["type"].string.map { "（\($0)）" } ?? ""))
            default: break
            }
            return .more
        }

        /// Text from the separate words and punctuation marks. A mark says
        /// which side it attaches to.
        func said(_ v: JSON) -> String {
            var text = "", glued = true
            for r in v["results"].array ?? [] {
                guard let piece = r["alternatives"][0]["content"].string, !piece.isEmpty else { continue }
                let side = r["type"] == "punctuation" ? r["attaches_to"].string ?? "previous" : "none"
                if glued || side == "previous" || side == "both" {
                    text += piece
                } else {
                    // Some models mix languages but name one delimiter.
                    text = delimiter == " " ? Joiner.join(text, piece) : text + delimiter + piece
                }
                glued = side == "next" || side == "both"
            }
            return text
        }
    }
}
