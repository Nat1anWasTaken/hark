import Foundation
import STTCore

/// Services with an OpenAI-style `POST {base}/audio/transcriptions`: a clip
/// goes up and `{"text": …}` comes back. Adding one is an entry in `all`.
struct OpenAICompatible: STTProvider {
    let id: String
    let name: String
    let environmentKey: String?
    /// Nil when the user sets it, for their own server; the key is then
    /// optional.
    var base: String?
    var models: [Choice] = []
    var modelHelp = "辨識模型。可以更新清單取得目前有的模型。"
    /// Which entries of `GET {base}/models` can transcribe. Nil when the
    /// service can't list them.
    var isSpeechModel: (@Sendable (JSON) -> Bool)?
    /// An address that only accepts valid keys, if `{base}/models` takes any.
    var keyCheck: String?
    /// What to send as the language when none is chosen.
    var automaticLanguage: String?

    let mode = Mode.chunked
    var needsKey: Bool { base != nil }

    static let all: [any STTProvider] = [
        OpenAICompatible(
            id: "groq", name: "Groq", environmentKey: "GROQ_API_KEY", base: "https://api.groq.com/openai/v1",
            models: [Choice("whisper-large-v3-turbo", "Whisper Large v3 Turbo"), Choice("whisper-large-v3", "Whisper Large v3")],
            modelHelp: "Turbo 比較快也比較便宜，Large v3 比較準。Groq 每次請求至少以 10 秒計費。",
            isSpeechModel: { $0["id"].string?.lowercased().contains("whisper") == true }
        ),
        OpenAICompatible(
            id: "together", name: "Together AI", environmentKey: "TOGETHER_API_KEY", base: "https://api.together.ai/v1",
            models: [Choice("openai/whisper-large-v3", "Whisper Large v3"), Choice("nvidia/parakeet-tdt-0.6b-v3", "Parakeet TDT 0.6B v3")],
            modelHelp: "辨識模型。Parakeet 會忽略提示。",
            // Left out, it assumes English.
            automaticLanguage: "auto"
        ),
        OpenAICompatible(
            id: "deepinfra", name: "DeepInfra", environmentKey: "DEEPINFRA_API_KEY", base: "https://api.deepinfra.com/v1/openai",
            models: [
                Choice("openai/whisper-large-v3-turbo", "Whisper Large v3 Turbo"), Choice("openai/whisper-large-v3", "Whisper Large v3"),
                Choice("Qwen/Qwen3-ASR-1.7B", "Qwen3 ASR 1.7B"), Choice("mistralai/Voxtral-Small-24B-2507", "Voxtral Small 24B"),
            ],
            isSpeechModel: { $0["metadata"]["tags"].array?.contains("stt") == true },
            keyCheck: "https://api.deepinfra.com/v1/me"
        ),
        OpenAICompatible(
            id: "selfhosted", name: "自架伺服器", environmentKey: "STT_SERVER_API_KEY",
            modelHelp: "伺服器認得的模型名稱。可以更新清單，看伺服器有哪些模型。whisper.cpp 會忽略這項。",
            isSpeechModel: { _ in true }
        ),
    ]

    func fields(_ s: Settings) -> [Field] {
        var f: [Field] = []
        if base == nil {
            f.append(.text(
                "base_url", "伺服器網址",
                "任何與 OpenAI 相容的伺服器：speaches、LocalAI、vLLM，或以 --request-path /v1/audio --inference-path /transcriptions 啟動的 whisper.cpp。",
                default: "http://localhost:8000/v1", placeholder: "http://localhost:8000/v1"
            ))
        }
        return f + [
            .secret(help: base == nil ? "伺服器需要時才填。" : ""),
            .select("model", "模型", modelHelp, default: models.first?.value ?? "", models, custom: true, source: isSpeechModel == nil ? nil : "models"),
            .select("language", "語言", "指定你說的語言會更準。", default: "", Languages.iso, custom: true),
            .text("prompt", "提示", "選填。給模型的背景或用詞。", placeholder: "例如 人名：Nathan、Kubernetes"),
        ] + Chunked.fields
    }

    func address(_ s: Settings) throws -> String {
        guard var b = base ?? s.text("base_url") else { throw STTError("請先設定伺服器網址。") }
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    func key(_ s: Settings) throws -> String? { needsKey ? try apiKey(s) : s.text(Field.apiKey) }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request(keyCheck ?? address(s) + "/models", bearer: key(s)))
    }

    func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice] {
        guard let isSpeechModel else { throw STTError("這份清單無法更新。") }
        let v = try await HTTP.json(HTTP.request(address(s) + "/models", bearer: key(s)))
        guard let list = v["data"].array ?? v.array else { throw STTError("伺服器的回應看不懂。") }
        return list.filter(isSpeechModel).compactMap { m in
            m["id"].string.map { Choice($0, m["name"].string ?? m["display_name"].string) }
        }.sorted { $0.label < $1.label }
    }

    func form(_ s: Settings, _ clip: Data) -> Multipart {
        var f = Multipart()
        f.add("file", file: "audio.wav", type: "audio/wav", clip)
        f.add("response_format", "json")
        if let v = s.text("model") { f.add("model", v) }
        if let v = s.text("language") ?? automaticLanguage { f.add("language", v) }
        if let v = s.text("prompt") { f.add("prompt", v) }
        return f
    }

    func request(_ s: Settings, _ clip: Data) throws -> URLRequest {
        var r = try HTTP.request(address(s) + "/audio/transcriptions", bearer: key(s))
        form(s, clip).apply(to: &r)
        return r
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        // Wrong settings fail here, before anything is said.
        _ = try request(s, Data())
        try await Chunked.run(s, audio, sink) { try await HTTP.json(request(s, $0))["text"].string ?? "" }
    }
}
