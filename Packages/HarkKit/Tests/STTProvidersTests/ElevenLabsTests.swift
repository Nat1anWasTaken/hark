import STTCore
import STTTesting
import Testing
@testable import STTProviders

private func settings(_ values: [String: JSON] = [:]) -> Settings { ElevenLabs().filled(Settings(values)) }

@Test func elevenLabsURL() {
    var s = settings(["keyterms": Settings.parseTags("murmur, Nathan Lee"), "multilang": true])
    #expect(ElevenLabs.url(s) == "wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=scribe_v3_live&audio_format=pcm_16000"
        + "&commit_strategy=vad&vad_silence_threshold_secs=1.50&multilang_mode=true&keyterms=murmur&keyterms=Nathan%20Lee")
    s = settings(["model": "scribe_v2_realtime", "multilang": true, "region": "eu", "language": "zh", "no_verbatim": true])
    let u = ElevenLabs.url(s)
    #expect(u.hasPrefix("wss://api.eu.residency.elevenlabs.io/") && u.hasSuffix("&language_code=zh&no_verbatim=true"))
    #expect(!u.contains("multilang"))
    s["keyterms"] = JSON((0..<120).map { "t\($0)" })
    #expect(ElevenLabs.url(s).hasSuffix("&keyterms=t99"))
}

@Test func elevenLabsTurnPredictionNeedsV3() {
    let s = settings(["commit_strategy": "turn_prediction"])
    #expect(s["commit_strategy"] == "turn_prediction")
    #expect(!ElevenLabs.url(s).contains("vad_silence"))
    #expect(settings(["model": "scribe_v2_realtime", "commit_strategy": "turn_prediction"])["commit_strategy"] == "vad")
}

@Test func elevenLabsFinishesWithTheLastSegment() throws {
    let r = Recorder()
    var h = ElevenLabs.Handler()
    _ = try h.message(#"{"message_type":"partial_transcript","text":" Hel"}"#, r.sink)
    #expect(r.interim == "Hel")
    _ = try h.message(#"{"message_type":"committed_transcript","text":"Hello."}"#, r.sink)
    #expect(h.quietPeriod == nil)
    _ = h.end()
    _ = try h.message(#"{"message_type":"committed_transcript","text":" Bye."}"#, r.sink)
    #expect(h.quietPeriod != nil, "another segment may follow, so it waits a moment")
    #expect(r.finals == ["Hello.", "Bye."] && r.interim == "")
}

@Test func elevenLabsErrors() throws {
    let r = Recorder()
    var h = ElevenLabs.Handler()
    #expect(try h.message(#"{"message_type":"session_started","session_id":"x","config":{}}"#, r.sink) == .more)
    _ = try h.message(#"{"message_type":"commit_throttled","error":"too soon"}"#, r.sink)
    #expect(r.events == [.info("ElevenLabs：too soon")])
    #expect(throws: STTError("Invalid API key")) { try h.message(#"{"message_type":"auth_error","error":"Invalid API key"}"#, r.sink) }
    #expect(throws: STTError("發生錯誤（quota_exceeded）")) { try h.message(#"{"message_type":"quota_exceeded"}"#, r.sink) }
    #expect(throws: STTError("odd")) { try h.message(#"{"message_type":"something_new","error":"odd"}"#, r.sink) }
}

@Test func elevenLabsExchange() async throws {
    let server = try await FakeServer { _, f in
        guard case .text(let t) = f, t.contains(#""commit":true"#) else { return .init([#"{"message_type":"partial_transcript","text":"Hel"}"#]) }
        return .init([#"{"message_type":"committed_transcript","text":"Hello."}"#])
    }
    let r = Recorder()
    let context = String(repeating: "字", count: 60)
    try await WebSocket.connect(server.url).stream(.holding([[1, 2], [3]]), ElevenLabs.Handler(context: context), r.sink)
    #expect(r.finals == ["Hello."])
    let sent = try server.frames.map { if case .text(let t) = $0 { try JSON(parsing: t) } else { JSON.null } }
    #expect(sent.count == 3)
    // The context goes once, no longer than the service takes.
    #expect(sent[0] == [
        "message_type": "input_audio_chunk", "audio_base_64": "AQACAA==", "commit": false, "sample_rate": 16000,
        "previous_text": .string(String(context.prefix(50))),
    ])
    #expect(sent[1] == ["message_type": "input_audio_chunk", "audio_base_64": "AwA=", "commit": false, "sample_rate": 16000])
    #expect(sent[2] == ["message_type": "input_audio_chunk", "audio_base_64": "", "commit": true, "sample_rate": 16000])
}
