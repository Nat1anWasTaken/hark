import STTCore
import STTTesting
import Testing
@testable import STTProviders

@Test func revAIJoinsElements() throws {
    let r = Recorder()
    var h = RevAI.Handler()
    _ = try h.message(#"{"type":"partial","ts":1.01,"end_ts":2.2,"elements":[{"type":"text","value":"one"},{"type":"text","value":"tooth"}]}"#, r.sink)
    #expect(r.interim == "one tooth")
    _ = try h.message(#"{"type":"partial","elements":[{"type":"text","value":"今天"},{"type":"text","value":"天氣"}]}"#, r.sink)
    #expect(r.interim == "今天天氣")
    _ = try h.message(#"{"type":"final","elements":[{"type":"text","value":"One"},{"type":"punct","value":" "},{"type":"text","value":"two"},{"type":"punct","value":"."}]}"#, r.sink)
    #expect(r.finals == ["One two."] && r.interim == "")
}

@Test func revAIURL() {
    var s = RevAI().filled(Settings(["filter_profanity": true, "priority": "speed", "max_segment_secs": 3]))
    #expect(RevAI.url(s, key: "k") == "wss://api.rev.ai/speechtotext/v1/stream?access_token=k"
        + "&content_type=audio%2Fx-raw%3Blayout%3Dinterleaved%3Brate%3D16000%3Bformat%3DS16LE%3Bchannels%3D1"
        + "&transcriber=machine_v2&priority=speed&filter_profanity=true&max_segment_duration_seconds=5")
    // These work in English only.
    s["language"] = "ja"
    s["region"] = "eu"
    let u = RevAI.url(s, key: "k")
    #expect(u.hasPrefix("wss://ec1.api.rev.ai/") && u.contains("&language=ja"))
    #expect(!u.contains("filter_profanity") && !u.contains("transcriber") && !u.contains("priority"))
    #expect(!RevAI().fields(s).contains { $0.key == "filter_profanity" })
}

@Test func revAIExchange() async throws {
    let server = try await FakeServer { _, f in
        f == .text("EOS")
            ? .init([#"{"type":"final","elements":[{"type":"text","value":"Hi"},{"type":"punct","value":"."}]}"#], close: (1000, ""))
            : .init([#"{"type":"connected","id":"x"}"#])
    }
    let r = Recorder()
    try await RevAI().run(at: server.url, .holding([[1], [2]]), r.sink)
    #expect(server.frames == [.pcm([1]), .pcm([2]), .text("EOS")])
    #expect(r.events.first == .connected && r.finals == ["Hi."])
}

@Test(.timeLimit(.minutes(1))) func revAIExplainsCloseCodes() async throws {
    let server = try await FakeServer { _, _ in .init(close: (4003, "")) }
    let feed = AudioFeed()
    feed.push([1])
    await #expect(throws: STTError("額度用完了。伺服器關閉了連線（4003）。")) { try await RevAI().run(at: server.url, feed, Recorder().sink) }
    #expect(RevAI.explain(StatusError(401, "")) as? StatusError == StatusError(401, ""))
}
