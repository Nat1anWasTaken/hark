import Foundation
import STTCore
import Testing
@testable import STTProviders

@Test func googleCloudRequest() throws {
    let p = GoogleCloud()
    var s = p.filled(Settings())
    s["api_key"] = "k"
    s["alternative_languages"] = Settings.parseTags("a, b, c, d")
    s["phrases"] = Settings.parseTags("Kubernetes, Nathan")
    let r = try p.request(s, wav([1, -2], rate: 16_000))
    #expect(r.url?.absoluteString == "https://speech.googleapis.com/v1/speech:recognize" && r.httpMethod == "POST")
    #expect(r.value(forHTTPHeaderField: "x-goog-api-key") == "k")
    let body = try JSON(parsing: r.httpBody ?? Data())
    #expect(body["config"] == [
        "encoding": "LINEAR16", "sampleRateHertz": 16000, "languageCode": "en-US", "model": "latest_long",
        "enableAutomaticPunctuation": true, "profanityFilter": false,
        "alternativeLanguageCodes": ["a", "b", "c"], "speechContexts": [["phrases": ["Kubernetes", "Nathan"]]],
    ])
    #expect(body["audio"]["content"].string == AudioFeed.bytes([1, -2]).base64EncodedString(), "samples only")
}

@Test func googleCloudText() throws {
    let v = try JSON(parsing: #"{"results":[{"alternatives":[{"transcript":"hello there"},{"transcript":"no"}]},{"alternatives":[{"transcript":" how are you"}]}]}"#)
    #expect(GoogleCloud.text(v) == "hello there how are you")
    #expect(GoogleCloud.text(["results": [["alternatives": [["transcript": "你好"]]], ["alternatives": [["transcript": "世界"]]]]]) == "你好世界")
    #expect(GoogleCloud.text([:]) == "", "silence")
}

@Test func geminiRequest() throws {
    let p = Gemini()
    var s = p.filled(Settings())
    s["api_key"] = "k"
    let r = try p.request(s, Data("RIFF".utf8))
    #expect(r.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-transcribe-1:generateContent")
    #expect(r.httpMethod == "POST" && r.value(forHTTPHeaderField: "x-goog-api-key") == "k")
    let audio: JSON = ["inlineData": ["mimeType": "audio/wav", "data": "UklGRg=="]]
    #expect(try JSON(parsing: r.httpBody ?? Data()) == [
        "contents": [["parts": [audio]]], "generationConfig": ["audioTranscriptionConfig": ["mode": "VERBATIM"]],
    ])
    s["languages"] = ["zh-TW"]
    s["vocabulary"] = ["Nathan"]
    #expect(Gemini.body(s, Data())["generationConfig"]["audioTranscriptionConfig"] == [
        "mode": "VERBATIM", "languageCodes": ["zh-TW"], "customVocabulary": ["Nathan"],
    ])

    // General models get a prompt, their own setting.
    s["model"] = "gemini-3.5-flash-lite"
    s = p.filled(s)
    #expect(p.fields(s).contains { $0.key == "prompt" } && !p.fields(s).contains { $0.key == "mode" })
    #expect(Gemini.body(s, Data("RIFF".utf8)) == [
        "contents": [["parts": [["text": .string(Gemini.prompt)], audio]]], "generationConfig": ["temperature": 0],
    ])
    s["prompt"] = " "
    #expect(Gemini.body(s, Data())["contents"][0]["parts"][0]["text"].string == Gemini.prompt)
}

@Test func geminiText() throws {
    let v = try JSON(parsing: #"{"candidates":[{"content":{"parts":[{"audioTranscription":{"text":"Hello."}},{"audioTranscription":{"text":"Hi."}}]}}]}"#)
    #expect(Gemini.text(v) == "Hello. Hi.")
    #expect(Gemini.text(["candidates": [["content": ["parts": [["text": "你好。"], ["text": " "], ["text": "世界\n"]]]]]]) == "你好。世界")
}

@Test func geminiModels() throws {
    let v = try JSON(parsing: """
        {"models":[
          {"name":"models/gemini-transcribe-1","displayName":"Transcribe","supportedGenerationMethods":["generateContent"]},
          {"name":"models/gemini-9-flash","supportedGenerationMethods":["countTokens","generateContent"]},
          {"name":"models/gemini-9-pro","supportedGenerationMethods":["generateContent"]},
          {"name":"models/flash-embed","supportedGenerationMethods":["embedContent"]}]}
        """)
    #expect(try Gemini.models(v) == [Choice("gemini-transcribe-1", "Transcribe"), Choice("gemini-9-flash")])
}
