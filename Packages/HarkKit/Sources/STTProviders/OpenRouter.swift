import Foundation
import STTCore

/// OpenRouter has no streaming recognition. Clips go up inside JSON, as
/// base64, and `{"text": …}` comes back.
struct OpenRouter: STTProvider {
    let id = "openrouter"
    let name = "OpenRouter"
    let mode = Mode.chunked
    let environmentKey: String? = "OPENROUTER_API_KEY"

    private let base = "https://openrouter.ai/api/v1"

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .select("model", "模型", "OpenRouter 上任何能辨識語音的模型。可以更新清單取得目前有的模型。", default: "openai/gpt-4o-transcribe", [
                Choice("openai/gpt-4o-transcribe", "OpenAI: GPT-4o Transcribe"),
                Choice("openai/gpt-4o-mini-transcribe", "OpenAI: GPT-4o mini Transcribe"),
            ], custom: true, source: "openrouter_models"),
            .select("language", "語言", "指定你說的語言會更準。", default: "", Languages.iso, custom: true),
            .text("prompt", "提示", "選填。給模型的背景或用詞。", placeholder: "例如 人名：Nathan、Kubernetes"),
        ] + Chunked.fields
    }

    func testKey(_ s: Settings) async throws {
        // The model list is public; this only answers to a valid key.
        try await HTTP.send(HTTP.request(base + "/key", bearer: apiKey(s)))
    }

    func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice] {
        // Works without a key too.
        let v = try await HTTP.json(HTTP.request(base + "/models?output_modalities=transcription", bearer: s.text(Field.apiKey)))
        return try Self.models(v)
    }

    static func models(_ v: JSON) throws -> [Choice] {
        guard let list = v["data"].array ?? v.array else { throw STTError("伺服器的回應看不懂。") }
        return list.compactMap { m in m["id"].string.map { Choice($0, m["name"].string) } }.sorted { $0.label < $1.label }
    }

    func request(_ s: Settings, _ clip: Data) throws -> URLRequest {
        var body: JSON = [
            "model": .string(s.string("model")),
            "input_audio": ["data": .string(clip.base64EncodedString()), "format": "wav"],
        ]
        for key in ["language", "prompt"] {
            if let v = s.text(key) { body[key] = .string(v) }
        }
        return try HTTP.post(base + "/audio/transcriptions", json: body, bearer: apiKey(s))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        // Wrong settings fail here, before anything is said.
        _ = try request(s, Data())
        try await Chunked.run(s, audio, sink) { try await HTTP.json(request(s, $0))["text"].string ?? "" }
    }
}
