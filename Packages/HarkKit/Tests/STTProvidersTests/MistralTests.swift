import STTCore
import STTTesting
import Testing
@testable import STTProviders

@Test func mistralSession() async throws {
    let server = try await FakeServer { _, f in
        guard case .text(let t) = f else { return .init() }
        if t == "hello" { return .init([#"{"type":"session.created"}"#]) }
        if t.contains("session.update") { return .init([#"{"type":"session.updated"}"#]) }
        if t.contains("input_audio.append") { return .init([" Hi", ",", " there.", " Hello"].map { #"{"type":"transcription.text.delta","text":"\#($0)"}"# }) }
        return .init([#"{"type":"transcription.done","text":""}"#])
    }
    let p = Mistral(), s = p.filled(Settings())
    let socket = try await WebSocket.connect(server.url)
    // The real one speaks first; this one has to be asked.
    try await socket.send(.text("hello"))
    let r = Recorder()
    try await Mistral.session(socket, s, .holding([[1, 2]]), r.sink)
    #expect(r.finals == ["Hi, there.", "Hello"])
    #expect(r.events.contains(.interim(" Hi,")) && r.interim == "")
    #expect(server.frames == [
        .text("hello"), .json(Mistral.update(s)),
        .json(["type": "input_audio.append", "audio": "AQACAA=="]), .json(["type": "input_audio.end"]),
    ])
}

@Test func mistralErrorsStopTheSession() {
    var h = Mistral.Handler()
    #expect(throws: STTError("Session fields cannot be changed")) {
        try h.message(#"{"type":"error","error":{"message":"Session fields cannot be changed","code":3051}}"#, Recorder().sink)
    }
}

@Test func mistralSettings() {
    var s = Mistral().filled(Settings())
    s["delay_ms"] = 500
    #expect(Mistral.update(s) == ["type": "session.update", "session": [
        "audio_format": ["encoding": "pcm_s16le", "sample_rate": 16000], "target_streaming_delay_ms": 480,
    ]])
    s["language"] = "zh"
    s["context_bias"] = ["Kubernetes"]
    let m = Mistral.update(s)["session"]
    #expect(m["language"] == "zh" && m["context_bias"] == ["Kubernetes"])
    #expect(Mistral.url(s) == "wss://api.mistral.ai/v1/audio/transcriptions/realtime?model=voxtral-mini-transcribe-realtime-3")
}

@Test func mistralModels() {
    func model(_ id: String, _ realtime: Bool = true, deprecation: JSON = .null) -> JSON {
        ["id": .string(id), "capabilities": ["audio_transcription_realtime": .bool(realtime)], "deprecation": deprecation]
    }
    let list = [model("b"), model("a"), model("b"), model("chat", false), model("old", deprecation: "2026-01-01")]
    #expect(Mistral.realtime(list) == [Choice("a"), Choice("b")])
}
