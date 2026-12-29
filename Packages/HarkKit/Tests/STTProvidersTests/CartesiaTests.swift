import STTCore
import STTTesting
import Testing
@testable import STTProviders

@Test func cartesiaSession() async throws {
    let server = try await FakeServer { _, f in
        guard case .binary = f else { return .init([#"{"type":"turn.end","transcript":"And then?"}"#, #"{"type":"done"}"#]) }
        return .init([
            #"{"type":"turn.update","transcript":"Hey can you help"}"#,
            #"{"type":"turn.end","transcript":"Hey can you help me?"}"#,
            #"{"type":"turn.update","transcript":"And"}"#,
        ])
    }
    let p = Cartesia(endpoint: server.url)
    var s = p.filled(Settings())
    s[Field.apiKey] = "k"
    let feed = AudioFeed(), r = Recorder()
    let run = Task { await transcribe(p, s, feed, r.sink) }
    feed.push([1, 2])
    while r.interim != "And" { try await Task.sleep(for: .milliseconds(5)) }
    feed.finish()
    await run.value
    #expect(r.events == [
        .connected, .interim("Hey can you help"), .final("Hey can you help me?"), .interim("And"), .final("And then?"), .ended(nil),
    ])
    #expect(server.frames == [.pcm([1, 2]), .text(#"{"type":"close"}"#)])
    #expect(server.headers.first?["x-api-key"] == "k")
}

@Test func cartesiaKeepsAnOpenTurn() throws {
    let r = Recorder()
    var h = Cartesia.Handler()
    _ = try h.message(#"{"type":"turn.update","transcript":"And then"}"#, r.sink)
    #expect(h.end() == [.json(["type": "close"])])
    #expect(!h.finished)
    h.closed(r.sink)
    #expect(r.finals == ["And then"])
    // A short sentence may not have shown up yet when the audio ends.
    let late = Recorder()
    var idle = Cartesia.Handler()
    _ = idle.end()
    #expect(try idle.message(#"{"type":"turn.end","transcript":"Yes."}"#, late.sink) == .more, "another turn may follow")
    #expect(!idle.finished && late.finals == ["Yes."])
}

@Test func cartesiaURL() {
    let p = Cartesia()
    var s = p.filled(Settings())
    s["language_hints"] = ["en"]
    s["keyterms"] = ["Hark"]
    #expect(p.url(s) == "wss://api.cartesia.ai/stt/turns/websocket?model=ink-2&encoding=pcm_s16le&sample_rate=16000&cartesia_version=2026-08-14&turn_end_threshold=0.30&keyterm=Hark")
    #expect(!p.fields(s).contains { $0.key == "language_hints" })
    s["model"] = "ink-preview"
    s["language_hints"] = ["en", "zh", "ja", "ko", "fr", "de", "it"]
    #expect(p.url(s).contains("&language_hint=en&") && p.url(s).contains("&language_hint=de&keyterm"))
    #expect(p.fields(s).contains { $0.key == "language_hints" })
}

@Test func cartesiaModels() {
    #expect(Cartesia.streaming([["id": "a"], ["id": "b", "modes": ["batch"]], ["id": "c", "modes": ["batch", "stream"]]]) == [Choice("a"), Choice("c")])
}
