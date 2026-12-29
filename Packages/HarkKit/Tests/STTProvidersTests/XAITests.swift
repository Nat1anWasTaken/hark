import STTCore
import STTTesting
import Testing
@testable import STTProviders

@Test func xaiSession() async throws {
    let server = try await FakeServer { _, f in
        switch f {
        case .text("hello"): .init([#"{"type":"transcript.created"}"#])
        case .binary: .init([
            #"{"type":"transcript.partial","text":" Hi there","is_final":false}"#,
            #"{"type":"transcript.partial","text":"Hi there. Hello.","is_final":true,"speech_final":true,"start":1.0,"duration":2.0}"#,
        ])
        default: .init([#"{"type":"transcript.partial","text":"Bye.","is_final":true}"#, #"{"type":"transcript.done"}"#])
        }
    }
    let socket = try await WebSocket.connect(server.url)
    // The real one speaks first; this one has to be asked.
    try await socket.send(.text("hello"))
    let r = Recorder()
    try await XAI.session(socket, .holding([[1, 2]]), r.sink)
    #expect(r.events == [.connected, .interim("Hi there"), .final("Hi there. Hello."), .final("Bye.")])
    #expect(server.frames == [.text("hello"), .pcm([1, 2]), .text(#"{"type":"audio.done"}"#)])
}

@Test func xaiRefusal() async throws {
    let server = try await FakeServer { _, _ in .init([#"{"type":"error","message":"no such model"}"#]) }
    let socket = try await WebSocket.connect(server.url)
    try await socket.send(.text("hello"))
    let r = Recorder()
    await #expect(throws: STTError("no such model")) { try await XAI.session(socket, .holding([]), r.sink) }
    #expect(r.events.isEmpty)
}

@Test func xaiURL() {
    let p = XAI()
    var s = p.filled(Settings())
    s["keyterms"] = Settings.parseTags("Nathan Lee")
    #expect(XAI.url(s) == "wss://api.x.ai/v1/stt?model=grok-voice-transcribe-2.0&sample_rate=16000&encoding=pcm&interim_results=true&endpointing=400&keyterm=Nathan%20Lee")
    // Formatting comes with a language.
    #expect(!p.fields(s).contains { $0.key == "format" })
    s["language"] = "zh"
    s = p.filled(s)
    s["filler_words"] = true
    s["smart_turn"] = 0.7
    s["keyterms"] = JSON((0..<120).map(String.init))
    let u = XAI.url(s)
    #expect(u.contains("&language=zh&format=true&filler_words=true&keyterm=0&") && u.hasSuffix("&keyterm=99&smart_turn=0.70"))
}
