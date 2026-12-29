import STTCore
import STTTesting
import Testing
@testable import STTProviders

private let result = #"{"type":"Results","channel_index":[0,1],"duration":2.0,"start":1.0,"is_final":true,"speech_final":true,"channel":{"alternatives":[{"transcript":"Hello there. Hi!","confidence":0.9,"words":[{"word":"hello","punctuated_word":"Hello"}]}]}}"#

private func settings(_ values: [String: JSON] = [:]) -> Settings { Deepgram().filled(Settings(values)) }

@Test func deepgramNovaResults() throws {
    let r = Recorder()
    var h = Deepgram.Nova()
    _ = try h.message(result.replacing(#""is_final":true"#, with: #""is_final":false"#), r.sink)
    #expect(r.finals.isEmpty && r.interim == "Hello there. Hi!")
    _ = try h.message(result, r.sink)
    #expect(r.finals == ["Hello there. Hi!"] && r.interim == "")
    // An empty result takes back what was being worked out.
    r.sink.interim("um")
    _ = try h.message(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"","words":[]}]}}"#, r.sink)
    #expect(r.finals.count == 1 && r.interim == "")
    #expect(try h.message(#"{"type":"Metadata"}"#, r.sink) == .more)
    #expect(throws: STTError("bad model")) { try h.message(#"{"type":"Error","description":"bad model"}"#, r.sink) }
}

@Test func deepgramNovaURL() {
    var s = settings()
    s["keyterms"] = Settings.parseTags("Kubernetes, Nathan Lee")
    s["language_hints"] = ["en", "zh-TW"]
    #expect(Deepgram.url(s) == "wss://api.deepgram.com/v1/listen?model=nova-3&encoding=linear16&sample_rate=16000&channels=1&interim_results=true"
        + "&language=multi&language_hint=en&language_hint=zh-TW&smart_format=true&punctuate=true&endpointing=300&utterance_end_ms=1000"
        + "&keyterm=Kubernetes&keyterm=Nathan%20Lee")
    s = settings(["model": "nova-2", "region": "eu", "keywords": ["Kubernetes:2"], "utterance_end_ms": 500])
    let u = Deepgram.url(s)
    #expect(u.hasPrefix("wss://api.eu.deepgram.com/v1/listen?model=nova-2&"))
    #expect(u.contains("&language=en&") && u.contains("&utterance_end_ms=1000") && u.hasSuffix("&keywords=Kubernetes%3A2"))
    s["utterance_end_ms"] = 0
    #expect(!Deepgram.url(s).contains("utterance_end_ms"))
}

@Test func deepgramFluxURL() {
    var s = settings(["model": "flux-general-multi"])
    let keys = Deepgram().fields(s).map(\.key)
    #expect(!keys.contains("language") && !keys.contains("endpointing") && keys.contains("language_hints"))
    s["language_hints"] = ["en", "es"]
    #expect(Deepgram.url(s) == "wss://api.deepgram.com/v2/listen?model=flux-general-multi&encoding=linear16&sample_rate=16000"
        + "&eot_threshold=0.70&eot_timeout_ms=5000&language_hint=en&language_hint=es")
    s["model"] = "flux-general-en"
    #expect(!Deepgram.url(s).contains("language_hint"))
}

@Test func deepgramNormalizesLanguage() {
    #expect(settings(["model": "nova-2-meeting", "language": "ja"]).string("language") == "en")
    #expect(settings(["model": "nova-3-medical", "language": "ja"]).string("language") == "multi")
    #expect(settings(["model": "nova-2", "language": "ja"]).string("language") == "ja")
    // Typed by hand.
    #expect(settings(["model": "nova-2-meeting", "language": "xx"]).string("language") == "xx")
}

@Test func deepgramFluxTurns() throws {
    let r = Recorder()
    var h = Deepgram.Flux()
    _ = try h.message(#"{"type":"TurnInfo","event":"Update","transcript":"I need"}"#, r.sink)
    #expect(r.interim == "I need")
    #expect(h.end() == [.text(#"{"type":"ForceEndTurn"}"#), .text(#"{"type":"CloseStream"}"#)])
    _ = try h.message(#"{"type":"TurnInfo","event":"EndOfTurn","transcript":"I need to cancel."}"#, r.sink)
    #expect(r.finals == ["I need to cancel."])
    _ = try h.message(#"{"type":"Warning","code":"FORCE_END_TURN_NO_ACTIVE_TURN","description":"no turn"}"#, r.sink)
    #expect(!r.events.contains(.info("Deepgram：no turn")))
    _ = try h.message(#"{"type":"Warning","description":"slow"}"#, r.sink)
    #expect(r.events.last == .info("Deepgram：slow"))
    #expect(throws: STTError("bad（X1）")) { try h.message(#"{"type":"Error","description":"bad","code":"X1"}"#, r.sink) }
}

@Test func deepgramFluxKeepsATurnThatNeverEnded() throws {
    let r = Recorder()
    var h = Deepgram.Flux()
    _ = try h.message(#"{"type":"TurnInfo","event":"Update","transcript":"I need"}"#, r.sink)
    h.closed(r.sink)
    #expect(r.finals == ["I need"] && r.interim == "")
}

@Test func deepgramNovaExchange() async throws {
    let server = try await FakeServer { _, f in
        f == .text(#"{"type":"CloseStream"}"#) ? .init([result], close: (1000, "")) : .init()
    }
    let r = Recorder()
    try await WebSocket.connect(server.url).stream(.holding([[1, 2], [3]]), Deepgram.Nova(), r.sink)
    #expect(server.frames == [.pcm([1, 2]), .pcm([3]), .text(#"{"type":"CloseStream"}"#)])
    #expect(r.finals == ["Hello there. Hi!"])
}

@Test(.timeLimit(.minutes(1))) func deepgramFluxExchange() async throws {
    let server = try await FakeServer { _, f in
        switch f {
        case .binary: .init([#"{"type":"TurnInfo","event":"Update","transcript":"I need"}"#])
        case .text(#"{"type":"ForceEndTurn"}"#): .init([#"{"type":"TurnInfo","event":"EndOfTurn","transcript":"I need to cancel."}"#])
        default: .init(close: (1000, ""))
        }
    }
    let feed = AudioFeed(), r = Recorder()
    let socket = try await WebSocket.connect(server.url)
    async let done: Void = socket.stream(feed, Deepgram.Flux(), r.sink)
    feed.push([1])
    while r.interim.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    feed.finish()
    try await done
    #expect(r.finals == ["I need to cancel."] && r.interim == "")
}

/// A prompt is often one short sentence, over before the service has said
/// anything about it.
@Test(.timeLimit(.minutes(1))) func deepgramFluxKeepsAShortLastSentence() async throws {
    let server = try await FakeServer { _, f in
        f == .text(#"{"type":"CloseStream"}"#) ? .init([#"{"type":"TurnInfo","event":"EndOfTurn","transcript":"Yes."}"#], close: (1000, "")) : .init()
    }
    let r = Recorder()
    try await WebSocket.connect(server.url).stream(.holding([[1]]), Deepgram.Flux(), r.sink)
    #expect(r.finals == ["Yes."])
}
