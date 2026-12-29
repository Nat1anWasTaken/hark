import STTCore
import STTTesting
import Testing
@testable import STTProviders

private let transcript = #"""
    {"message":"AddTranscript","results":[
    {"type":"word","alternatives":[{"content":"Hello"}]},
    {"type":"punctuation","attaches_to":"previous","alternatives":[{"content":","}]},
    {"type":"word","alternatives":[{"content":"world"}]},
    {"type":"punctuation","alternatives":[{"content":"."}]},
    {"type":"punctuation","attaches_to":"next","alternatives":[{"content":"¿"}]},
    {"type":"word","alternatives":[{"content":"Hi"}]}]}
    """#

private func settings(_ values: [String: JSON] = [:]) -> Settings { Speechmatics().filled(Settings(values)) }

@Test func speechmaticsRebuildsText() throws {
    let v = try JSON(parsing: transcript)
    #expect(Speechmatics.Handler().said(v) == "Hello, world. ¿Hi")
    #expect(Speechmatics.Handler(delimiter: "").said(v) == "Hello,world.¿Hi")
    #expect(Speechmatics.Handler().said([:]) == "")
}

@Test func speechmaticsStartMessage() {
    var m = Speechmatics.start(settings(["language": "es-bilingual-en"]))
    var c = m["transcription_config"]
    #expect(m["message"] == "StartRecognition" && m["audio_format"]["sample_rate"] == 16000)
    #expect(c["language"] == "es" && c["domain"] == "bilingual-en" && c["model"] == "enhanced" && c["enable_entities"] == true)
    #expect(c["max_delay"].double == 1 && c["diarization"].isNull && c["additional_vocab"].isNull)
    let s = settings(["model": "melia-1", "language_hints": ["en", "cmn"], "additional_vocab": ["Nathan"], "max_delay": 9])
    #expect(!Speechmatics().fields(s).contains { $0.key == "language" })
    m = Speechmatics.start(s)
    c = m["transcription_config"]
    #expect(c["language"] == "multi" && c["language_hints"] == ["en", "cmn"] && c["domain"].isNull)
    #expect(c["additional_vocab"] == ["Nathan"] && c["max_delay"].double == 4)
}

@Test func speechmaticsExchange() async throws {
    let server = try await FakeServer { _, f in
        switch f {
        case .binary: .init([#"{"message":"AudioAdded"}"#, #"{"message":"Warning","reason":"slow"}"#])
        case .text(let t) where t.contains("StartRecognition"):
            .init([#"{"message":"Info"}"#, #"{"message":"RecognitionStarted","language_pack_info":{"word_delimiter":""}}"#])
        default:
            .init([
                #"{"message":"AddTranscript","results":[{"type":"word","alternatives":[{"content":"你"}]},{"type":"word","alternatives":[{"content":"好"}]}]}"#,
                #"{"message":"EndOfTranscript"}"#,
            ])
        }
    }
    let r = Recorder(), s = settings(["language": "cmn"])
    try await Speechmatics().run(on: WebSocket.connect(server.url), s, .holding([[1], [2]]), r.sink)
    #expect(server.frames == [.json(Speechmatics.start(s)), .pcm([1]), .pcm([2]), .text(#"{"last_seq_no":2,"message":"EndOfStream"}"#)])
    #expect(r.events.first == .connected && r.finals == ["你好"])
    #expect(r.events.contains(.info("Speechmatics：slow")))
}

@Test func speechmaticsErrors() async throws {
    let server = try await FakeServer { _, _ in .init([#"{"message":"Error","type":"not_authorised","reason":"No quota"}"#]) }
    let r = Recorder()
    await #expect(throws: STTError("No quota")) {
        try await Speechmatics().run(on: WebSocket.connect(server.url), settings(), .holding([]), r.sink)
    }
    #expect(r.events.isEmpty)
    var h = Speechmatics.Handler()
    #expect(throws: STTError("Too slow（timelimit_exceeded）")) {
        try h.message(#"{"message":"Error","type":"timelimit_exceeded","reason":"Too slow"}"#, r.sink)
    }
}
