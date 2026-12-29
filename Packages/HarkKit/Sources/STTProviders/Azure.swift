import Foundation
import STTCore

/// Azure AI Speech fast transcription, the part of the service that takes
/// whole clips over plain HTTP.
struct Azure: STTProvider {
    let id = "azure"
    let name = "Azure Speech"
    let mode = Mode.chunked
    let environmentKey: String? = "AZURE_SPEECH_KEY"

    /// Google Cloud uses the same list.
    static let locales = Languages.list("""
        en-US en-GB en-IN zh-CN zh-TW zh-HK ja-JP ko-KR es-ES es-MX fr-FR de-DE it-IT pt-BR pt-PT nl-NL ru-RU pl-PL
        tr-TR ar-SA hi-IN vi-VN th-TH id-ID
        """)

    func fields(_ s: Settings) -> [Field] {
        [
            .secret(),
            .text("region", "地區", "你的 Speech 資源所在的地區，例如 eastus 或 westeurope。", placeholder: "例如 eastus"),
            .text("endpoint", "端點網址", "選填。你的資源專屬的網址；填了就不會用到地區。", placeholder: "https://<資源名稱>.cognitiveservices.azure.com"),
            .select("locale", "語言", "不指定時，由多語模型自己判斷。", default: "", [Choice("", "自動偵測（多語模型）")] + Self.locales, custom: true),
            .tags("phrases", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
            .select("profanity", "髒話", "髒話要怎麼顯示。", default: "Masked", [
                Choice("Masked", "用星號遮住"), Choice("Removed", "刪掉"), Choice("Tags", "加上標記"), Choice("None", "照原樣"),
            ]),
        ] + Chunked.fields
    }

    func endpoint(_ s: Settings) throws -> String {
        if var custom = s.text("endpoint") {
            while custom.hasSuffix("/") { custom.removeLast() }
            if !custom.isEmpty { return custom }
        }
        guard let region = s.text("region") else { throw STTError("請先設定 Azure 的地區或端點網址。") }
        return "https://\(region).api.cognitive.microsoft.com"
    }

    private func headers(_ s: Settings) throws -> [String: String] { ["Ocp-Apim-Subscription-Key": try apiKey(s)] }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request(endpoint(s) + "/sts/v1.0/issueToken", method: "POST", headers: headers(s)))
    }

    static func definition(_ s: Settings) -> JSON {
        var d: JSON = ["profanityFilterMode": .string(s.string("profanity"))]
        if let locale = s.text("locale") { d["locales"] = JSON([locale]) }
        let phrases = s.list("phrases")
        if !phrases.isEmpty { d["phraseList"]["phrases"] = JSON(phrases) }
        return d
    }

    func form(_ s: Settings, _ clip: Data) -> Multipart {
        var f = Multipart()
        f.add("audio", file: "audio.wav", type: "audio/wav", clip)
        f.add("definition", Self.definition(s).text)
        return f
    }

    func request(_ s: Settings, _ clip: Data) throws -> URLRequest {
        let url = try HTTP.url(endpoint(s) + "/speechtotext/transcriptions:transcribe", [("api-version", "2025-10-15")])
        var r = try HTTP.request(url, headers: headers(s))
        form(s, clip).apply(to: &r)
        return r
    }

    static func text(_ v: JSON) -> String {
        (v["combinedPhrases"].array ?? []).compactMap { $0["text"].string }.reduce("", Joiner.join)
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        // Wrong settings fail here, before anything is said.
        _ = try request(s, Data())
        try await Chunked.run(s, audio, sink) { try await Self.text(HTTP.json(request(s, $0))) }
    }
}
