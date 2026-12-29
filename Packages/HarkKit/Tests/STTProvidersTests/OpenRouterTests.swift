import Foundation
import STTCore
import Testing
@testable import STTProviders

@Test func openRouterRequest() throws {
    let p = OpenRouter()
    var s = p.filled(Settings())
    #expect(throws: STTError("還沒有設定 OpenRouter 的 API key。")) { try p.request(s, Data()) }
    s["api_key"] = "k"
    let r = try p.request(s, Data("RIFF".utf8))
    #expect(r.url?.absoluteString == "https://openrouter.ai/api/v1/audio/transcriptions" && r.httpMethod == "POST")
    #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer k")
    #expect(try JSON(parsing: r.httpBody ?? Data()) == ["model": "openai/gpt-4o-transcribe", "input_audio": ["data": "UklGRg==", "format": "wav"]])
    s["language"] = "zh"
    s["prompt"] = " 人名：Nathan "
    let body = try JSON(parsing: p.request(s, Data()).httpBody ?? Data())
    #expect(body["language"] == "zh" && body["prompt"] == "人名：Nathan")
}

@Test func openRouterModels() throws {
    let v = try JSON(parsing: #"{"data":[{"id":"z/b","name":"Zeta"},{"id":"a/a"},{"name":"no id"}]}"#)
    #expect(try OpenRouter.models(v) == [Choice("z/b", "Zeta"), Choice("a/a")])
    #expect(throws: STTError.self) { try OpenRouter.models(["error": "x"]) }
}
