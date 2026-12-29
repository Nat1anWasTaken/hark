import Foundation
import STTCore
import Testing
@testable import STTProviders

@Test func azureRequest() throws {
    let p = Azure()
    var s = p.filled(Settings())
    s["api_key"] = "k"
    #expect(throws: STTError("請先設定 Azure 的地區或端點網址。")) { try p.request(s, Data()) }
    s["region"] = "eastus"
    s["phrases"] = Settings.parseTags("Contoso")
    let r = try p.request(s, Data())
    #expect(r.url?.absoluteString == "https://eastus.api.cognitive.microsoft.com/speechtotext/transcriptions:transcribe?api-version=2025-10-15")
    #expect(r.httpMethod == "POST" && r.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key") == "k")
    #expect(p.form(s, Data()).texts == ["definition": [#"{"phraseList":{"phrases":["Contoso"]},"profanityFilterMode":"Masked"}"#]])

    s["locale"] = "zh-TW"
    #expect(Azure.definition(s)["locales"] == ["zh-TW"])
    s["endpoint"] = " https://me.cognitiveservices.azure.com// "
    #expect(try p.endpoint(s) == "https://me.cognitiveservices.azure.com")
}

@Test func azureText() throws {
    #expect(Azure.text(try JSON(parsing: #"{"durationMilliseconds":1200,"combinedPhrases":[{"text":"Hello world."}],"phrases":[]}"#)) == "Hello world.")
    #expect(Azure.text(["combinedPhrases": [["text": "你好"], ["text": "世界"], ["text": "OK"]]]) == "你好世界 OK")
    #expect(Azure.text([:]) == "")
}
