import Foundation
import STTCore

/// Google Cloud Speech-to-Text v1 `speech:recognize`. Streaming needs gRPC
/// and OAuth; with just an API key it only takes clips.
struct GoogleCloud: STTProvider {
    let id = "google"
    let name = "Google Cloud"
    let mode = Mode.chunked
    let environmentKey: String? = "GOOGLE_CLOUD_API_KEY"

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .select("model", "模型", "API key 所屬的專案要先啟用 Speech-to-Text API。Chirp 模型不能只用 API key，所以沒有列出。", default: "latest_long", [
                Choice("latest_long", "最新（長內容）"), Choice("latest_short", "最新（短句）"), Choice("default", "一般"), Choice("video", "影片"),
                Choice("phone_call", "電話"), Choice("medical_conversation", "醫療對話"), Choice("medical_dictation", "醫療口述"),
            ], custom: true),
            .select("language", "語言", "你說的語言。Google 一定要指定。", default: "en-US", Azure.locales, custom: true),
            .tags("alternative_languages", "其他語言", "你也可能說的其他語言，最多 3 種。", placeholder: "例如 zh-TW, ja-JP"),
            .tags("phrases", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .toggle("punctuation", "標點符號", "自動加上標點。", default: true),
            .toggle("profanity_filter", "遮蔽髒話", "", default: false),
        ] + Chunked.fields
    }

    func testKey(_ s: Settings) async throws {
        // No cheap read-only call takes an API key, so recognize a moment of
        // silence.
        try await HTTP.send(request(s, wav([Int16](repeating: 0, count: 1600), rate: Chunked.rate)))
    }

    static func config(_ s: Settings) -> JSON {
        var c: JSON = [
            "encoding": "LINEAR16",
            "sampleRateHertz": .int(Chunked.rate),
            "languageCode": .string(s.string("language")),
            "model": .string(s.string("model")),
            "enableAutomaticPunctuation": .bool(s.bool("punctuation")),
            "profanityFilter": .bool(s.bool("profanity_filter")),
        ]
        let others = s.list("alternative_languages").prefix(3)
        if !others.isEmpty { c["alternativeLanguageCodes"] = JSON(Array(others)) }
        let phrases = s.list("phrases")
        if !phrases.isEmpty { c["speechContexts"] = [["phrases": JSON(phrases)]] }
        return c
    }

    func request(_ s: Settings, _ clip: Data) throws -> URLRequest {
        // Bare samples, without the WAV header.
        let body: JSON = ["config": Self.config(s), "audio": ["content": .string(clip.dropFirst(44).base64EncodedString())]]
        return try HTTP.post("https://speech.googleapis.com/v1/speech:recognize", json: body, headers: ["x-goog-api-key": apiKey(s)])
    }

    /// The best guess of each result. They carry their own leading spaces in
    /// languages that have them, and are meant to be put together as they are.
    static func text(_ v: JSON) -> String {
        (v["results"].array ?? []).compactMap { $0["alternatives"][0]["transcript"].string }.joined()
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        // Wrong settings fail here, before anything is said.
        _ = try request(s, Data())
        try await Chunked.run(s, audio, sink) { try await Self.text(HTTP.json(request(s, $0))) }
    }
}

/// The Gemini API. Models made for transcription take a config; general ones
/// are asked with a prompt.
struct Gemini: STTProvider {
    let id = "gemini"
    let name = "Gemini"
    let mode = Mode.chunked
    let environmentKey: String? = "GEMINI_API_KEY"

    private let base = "https://generativelanguage.googleapis.com/v1beta"
    static let prompt = "Transcribe the speech in this audio verbatim, in the language spoken. Output only the transcript, or nothing if there is no speech."

    static func isTranscriber(_ model: String) -> Bool { model.contains("transcribe") }

    func fields(_ s: Settings) -> [Field] {
        var f: [Field] = [
            .secret(),
            .select("model", "模型", "Gemini Transcribe 專門用來辨識語音；一般模型則是用一段指示請它聽打。", default: "gemini-transcribe-1", [
                Choice("gemini-transcribe-1", "Gemini Transcribe 1"),
                Choice("gemini-3.5-transcribe", "Gemini 3.5 Transcribe"),
                Choice("gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite（一般模型）"),
            ], custom: true, source: "models"),
        ]
        if Self.isTranscriber(s.string("model")) {
            f += [
                .tags("languages", "語言", "選填。你會說的語言代碼，例如 en-US, zh-TW。留空會自動偵測。", placeholder: "自動"),
                .tags("vocabulary", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
                .select("mode", "寫法", "「逐字」保留你說的每個字；「整理過」會去掉贅字並排好格式。", default: "VERBATIM", [
                    Choice("VERBATIM", "逐字"), Choice("SMART", "整理過"),
                ]),
            ]
        } else {
            f.append(.text("prompt", "指示", "每段錄音都會附上這段指示。", default: Self.prompt, placeholder: Self.prompt))
        }
        return f + Chunked.fields
    }

    private func headers(_ s: Settings) throws -> [String: String] { ["x-goog-api-key": try apiKey(s)] }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request(base + "/models?pageSize=1", headers: headers(s)))
    }

    func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice] {
        try Self.models(await HTTP.json(HTTP.request(base + "/models?pageSize=1000", headers: headers(s))))
    }

    static func models(_ v: JSON) throws -> [Choice] {
        guard let list = v["models"].array else { throw STTError("伺服器的回應看不懂。") }
        return list.filter { $0["supportedGenerationMethods"].array?.contains("generateContent") == true }.compactMap { m in
            guard let name = m["name"].string, name.hasPrefix("models/") else { return nil }
            let id = String(name.dropFirst("models/".count))
            return isTranscriber(id) || id.contains("flash") ? Choice(id, m["displayName"].string) : nil
        }
    }

    static func body(_ s: Settings, _ clip: Data) -> JSON {
        let audio: JSON = ["inlineData": ["mimeType": "audio/wav", "data": .string(clip.base64EncodedString())]]
        guard isTranscriber(s.string("model")) else {
            return ["contents": [["parts": [["text": .string(s.text("prompt") ?? prompt)], audio]]], "generationConfig": ["temperature": 0]]
        }
        var config: JSON = ["mode": .string(s.string("mode"))]
        let languages = s.list("languages"), vocabulary = s.list("vocabulary")
        if !languages.isEmpty { config["languageCodes"] = JSON(languages) }
        if !vocabulary.isEmpty { config["customVocabulary"] = JSON(vocabulary) }
        return ["contents": [["parts": [audio]]], "generationConfig": ["audioTranscriptionConfig": config]]
    }

    func request(_ s: Settings, _ clip: Data) throws -> URLRequest {
        try HTTP.post("\(base)/models/\(s.string("model")):generateContent", json: Self.body(s, clip), headers: headers(s))
    }

    /// Transcription models answer in `audioTranscription`, general ones in
    /// `text`.
    static func text(_ v: JSON) -> String {
        (v["candidates"][0]["content"]["parts"].array ?? [])
            .compactMap { ($0["audioTranscription"]["text"].string ?? $0["text"].string)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .reduce("", Joiner.join)
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        // Wrong settings fail here, before anything is said.
        _ = try request(s, Data())
        try await Chunked.run(s, audio, sink) { try await Self.text(HTTP.json(request(s, $0))) }
    }
}
