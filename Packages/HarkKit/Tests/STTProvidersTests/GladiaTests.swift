import Foundation
import STTCore
import STTTesting
import Testing
@testable import STTProviders

private func settings(_ values: [String: JSON] = [:]) -> Settings { Gladia().filled(Settings(values)) }

@Test func gladiaConfig() {
    var c = Gladia.config(settings())
    #expect(c["sample_rate"] == 16000 && c["model"] == "solaria-1" && c["endpointing"] == 0.3)
    #expect(c["language_config"] == ["languages": [], "code_switching": false])
    #expect(c["messages_config"] == ["receive_partial_transcripts": true, "receive_final_transcripts": true, "receive_errors": true])
    #expect(c["realtime_processing"].isNull && c["pre_processing"].isNull)
    c = Gladia.config(settings(["translate_to": "fr", "vocabulary": ["Nathan"], "audio_enhancer": true]))
    #expect(c["realtime_processing"] == [
        "custom_vocabulary": true, "custom_vocabulary_config": ["vocabulary": ["Nathan"]],
        "translation": true, "translation_config": ["target_languages": ["fr"], "match_original_utterances": true],
    ])
    #expect(c["messages_config"]["receive_realtime_processing_events"] == true && c["pre_processing"]["audio_enhancer"] == true)
}

@Test func gladiaOpeningRequest() throws {
    var s = settings(["api_key": "k"])
    var r = try Gladia().opening(s)
    #expect(r.url?.absoluteString == "https://api.gladia.io/v2/live" && r.httpMethod == "POST")
    #expect(r.value(forHTTPHeaderField: "x-gladia-key") == "k")
    #expect(try JSON(parsing: r.httpBody ?? Data()) == Gladia.config(s))
    s["region"] = "eu-west"
    r = try Gladia().opening(s)
    #expect(r.url?.absoluteString == "https://api.gladia.io/v2/live?region=eu-west")
}

@Test func gladiaTranslation() throws {
    let r = Recorder()
    var h = Gladia.Handler(translated: true)
    _ = try h.message(#"{"type":"transcript","data":{"is_final":false,"utterance":{"text":"Hel"}}}"#, r.sink)
    #expect(r.interim == "Hel")
    _ = try h.message(#"{"type":"transcript","data":{"is_final":true,"utterance":{"text":"Hello."}}}"#, r.sink)
    #expect(r.finals.isEmpty)
    _ = try h.message(#"{"type":"translation","data":{"translated_utterance":{"text":" Bonjour."}}}"#, r.sink)
    #expect(r.finals == ["Bonjour."] && r.interim == "")
}

@Test func gladiaErrorsDontStop() throws {
    let r = Recorder()
    var h = Gladia.Handler()
    #expect(try h.message(#"{"type":"audio_chunk","error":{"message":"bad chunk"},"data":null}"#, r.sink) == .more)
    #expect(r.warnings == ["Gladia：bad chunk"])
}

@Test func gladiaExchange() async throws {
    let server = try await FakeServer { _, f in
        f == .text(#"{"type":"stop_recording"}"#)
            ? .init([#"{"session_id":"x","type":"transcript","data":{"id":"00-1","is_final":true,"utterance":{"start":0,"end":0.48,"text":"Hello world.","language":"en"}}}"#, #"{"type":"end_session","data":{}}"#])
            : .init()
    }
    let r = Recorder()
    try await WebSocket.connect(server.url).stream(.holding([[1], [2]]), Gladia.Handler(), r.sink)
    #expect(server.frames == [.pcm([1]), .pcm([2]), .text(#"{"type":"stop_recording"}"#)])
    #expect(r.finals == ["Hello world."])
}
