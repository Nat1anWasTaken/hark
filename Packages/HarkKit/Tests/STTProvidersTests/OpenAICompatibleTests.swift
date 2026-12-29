import Foundation
import STTCore
import Testing
@testable import STTProviders

private func provider(_ id: String) throws -> OpenAICompatible { try #require(Providers.find(id) as? OpenAICompatible) }

@Test func groqForm() throws {
    let p = try provider("groq")
    var s = p.filled(Settings())
    s["language"] = "zh"
    let f = p.form(s, wav([], rate: 16_000))
    #expect(f.texts == ["model": ["whisper-large-v3-turbo"], "language": ["zh"], "response_format": ["json"]])
    #expect(p.isSpeechModel?(["id": "whisper-large-v3"]) == true)
    #expect(p.isSpeechModel?(["id": "llama-3.3-70b"]) == false)
}

@Test(arguments: [
    ("groq", "https://api.groq.com/openai/v1"), ("together", "https://api.together.ai/v1"), ("deepinfra", "https://api.deepinfra.com/v1/openai"),
])
func hostedNeedsAKey(id: String, base: String) throws {
    let p = try provider(id)
    var s = p.filled(Settings())
    #expect(p.needsKey && !p.fields(s).contains { $0.key == "base_url" })
    #expect(throws: STTError.self) { try p.request(s, Data()) }
    s["api_key"] = "k"
    let r = try p.request(s, Data())
    #expect(r.url?.absoluteString == base + "/audio/transcriptions" && r.httpMethod == "POST")
    #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer k")
}

@Test func selfHostedNeedsNoKey() throws {
    let p = try provider("selfhosted")
    #expect(!p.needsKey)
    var s = p.filled(Settings())
    #expect(try p.address(s) == "http://localhost:8000/v1")
    s["base_url"] = " http://box:9000/v1/ "
    var r = try p.request(s, Data())
    #expect(r.url?.absoluteString == "http://box:9000/v1/audio/transcriptions" && r.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(p.form(s, Data()).texts == ["response_format": ["json"]], "the server's own model")
    s["api_key"] = "k"
    r = try p.request(s, Data())
    #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer k")
    s["base_url"] = " "
    #expect(throws: STTError("請先設定伺服器網址。")) { try p.request(s, Data()) }
}

@Test func togetherDetectsTheLanguage() throws {
    let p = try provider("together")
    var s = p.filled(Settings())
    #expect(p.form(s, Data()).texts["language"] == ["auto"])
    s["language"] = "ja"
    #expect(p.form(s, Data()).texts["language"] == ["ja"])
}

@Test func deepInfraFiltersModels() throws {
    let stt = try #require(try provider("deepinfra").isSpeechModel)
    #expect(stt(["id": "x", "metadata": ["tags": ["stt"]]]))
    #expect(!stt(["id": "x", "metadata": ["tags": ["llm"]]]) && !stt(["id": "x"]))
}
