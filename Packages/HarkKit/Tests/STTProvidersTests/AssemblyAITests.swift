import STTCore
import STTTesting
import Testing
@testable import STTProviders

@Test func assemblyAITurns() throws {
    let r = Recorder()
    var h = AssemblyAI.Handler()
    _ = try h.message(#"{"type":"Turn","end_of_turn":false,"transcript":"hello","utterance":"","words":[{"text":"hello","word_is_final":true},{"text":"wor","word_is_final":false}]}"#, r.sink)
    #expect(r.interim == "hello wor")
    _ = try h.message(#"{"type":"Turn","end_of_turn":true,"transcript":"Hello world.","utterance":"Hello world.","words":[{"text":"Hello"},{"text":"world."}]}"#, r.sink)
    #expect(r.finals == ["Hello world."] && r.interim == "")
    _ = try h.message(#"{"type":"Turn","end_of_turn":true,"transcript":" ","utterance":"Yeah.","words":[]}"#, r.sink)
    #expect(r.finals.last == "Yeah.")
    _ = try h.message(#"{"type":"Turn","end_of_turn":false,"transcript":"","words":[{"text":"今天"},{"text":"天氣"}]}"#, r.sink)
    #expect(r.interim == "今天天氣")
    #expect(try h.message(#"{"type":"Termination"}"#, r.sink) == .done)
    #expect(h.finished)
    #expect(throws: STTError("no credit")) { try h.message(#"{"type":"Error","error":"no credit"}"#, r.sink) }
}

@Test func assemblyAIURL() {
    var s = AssemblyAI().filled(Settings())
    #expect(AssemblyAI.url(s) == "wss://streaming.assemblyai.com/v3/ws?sample_rate=16000&encoding=pcm_s16le&speech_model=assemblyai-stt-3-7-realtime")
    s["language_codes"] = ["en", "zh"]
    s["region"] = "eu"
    s["mode"] = "balanced"
    s["max_turn_silence"] = 1600
    s["keyterms"] = ["Nathan Lee"]
    s["prompt"] = " standup "
    s["filter_profanity"] = true
    let u = AssemblyAI.url(s)
    #expect(u.hasPrefix("wss://streaming.eu.assemblyai.com/v3/ws?"))
    #expect(u.hasSuffix("&language_codes=%5B%22en%22%2C%22zh%22%5D&mode=balanced&max_turn_silence=1600"
        + "&keyterms_prompt=%5B%22Nathan%20Lee%22%5D&prompt=standup&filter_profanity=true"), "\(u)")
}

@Test func assemblyAIExchange() async throws {
    let server = try await FakeServer { _, f in
        f == .text(#"{"type":"Terminate"}"#)
            ? .init([#"{"type":"Turn","end_of_turn":true,"transcript":"Hi."}"#, #"{"type":"Termination"}"#])
            : .init([#"{"type":"Begin","id":"x"}"#])
    }
    let r = Recorder()
    let chunks = (1...3).map { [Int16](repeating: $0, count: 800) }
    try await WebSocket.connect(server.url).stream(.holding(chunks), AssemblyAI.Handler(), r.sink)
    // 100 ms at a time, then what's left.
    #expect(server.frames == [.pcm(chunks[0] + chunks[1]), .pcm(chunks[2]), .text(#"{"type":"Terminate"}"#)])
    #expect(r.finals == ["Hi."])
}

@Test func assemblyAIDropsATinyRest() {
    var h = AssemblyAI.Handler()
    #expect(h.audio([Int16](repeating: 0, count: 319)).isEmpty)
    #expect(h.end() == [.text(#"{"type":"Terminate"}"#)])
}
