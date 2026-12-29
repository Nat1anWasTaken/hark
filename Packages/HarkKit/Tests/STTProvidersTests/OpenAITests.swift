import STTCore
import STTTesting
import Testing
@testable import STTProviders

private func settings(_ model: String, _ more: [String: JSON] = [:]) -> Settings {
    OpenAI().filled(Settings(more.merging(["model": .string(model), Field.apiKey: "k"]) { $1 }))
}

private let transcription = "conversation.item.input_audio_transcription"

/// 50 ms at 24 kHz.
private let voice = tone(1200), quiet = [Int16](repeating: 0, count: 1200)

@Test func openAICommitsAtPauses() async throws {
    let commits = Locked(0)
    let server = try await FakeServer { _, f in
        guard f == .json(["type": "input_audio_buffer.commit"]) else { return .init() }
        let n = commits.with { $0 += 1; return $0 }
        return .init([
            #"{"type":"input_audio_buffer.committed","item_id":"\#(n)"}"#,
            #"{"type":"\#(transcription).delta","item_id":"\#(n)","delta":"Turn"}"#,
            #"{"type":"\#(transcription).completed","item_id":"\#(n)","transcript":"Turn \#(n)."}"#,
        ])
    }
    let p = OpenAI(endpoint: server.url), s = settings("gpt-live-transcribe"), r = Recorder()
    let chunks = Array(repeating: voice, count: 10) + Array(repeating: quiet, count: 10) + Array(repeating: voice, count: 10)
    await transcribe(p, s, .holding(chunks), r.sink)
    #expect(r.finals == ["Turn 1.", "Turn 2."] && r.events.last == .ended(nil))
    #expect(server.headers.first?["authorization"] == "Bearer k")
    #expect(server.frames.count == 1 + 30 + 2 && server.frames.first == .json(p.session(s)))
    // The first after 0.5 s of quiet, the second when the audio ends.
    #expect(server.frames.indices.filter { server.frames[$0] == .json(["type": "input_audio_buffer.commit"]) } == [21, 32])
    #expect(server.frames[1] == .json(["type": "input_audio_buffer.append", "audio": .string(AudioFeed.bytes(voice).base64EncodedString())]))
}

@Test func openAIWaitsForEveryItem() throws {
    let r = Recorder()
    var h = OpenAI.Handler()
    _ = try h.message(#"{"type":"input_audio_buffer.speech_started","item_id":"a","audio_start_ms":1000}"#, r.sink)
    _ = try h.message(#"{"type":"\#(transcription).delta","item_id":"a","delta":"Hel"}"#, r.sink)
    _ = try h.message(#"{"type":"input_audio_buffer.speech_stopped","item_id":"a","audio_end_ms":2500}"#, r.sink)
    _ = try h.message(#"{"type":"\#(transcription).delta","item_id":"b","delta":" Bye"}"#, r.sink)
    #expect(r.interim == "Hel Bye")
    _ = try h.message(#"{"type":"\#(transcription).completed","item_id":"a","transcript":"Hello."}"#, r.sink)
    #expect(r.finals == ["Hello."] && r.interim == "Bye")
    #expect(h.end() == [.json(["type": "input_audio_buffer.commit"])])
    _ = try h.message(#"{"type":"\#(transcription).failed","item_id":"b","error":{"message":"noise"}}"#, r.sink)
    #expect(r.warnings == ["OpenAI：noise"])
    #expect(!h.finished, "the last commit has no answer yet")
    _ = try h.message(#"{"type":"error","error":{"code":"input_audio_buffer_commit_empty"}}"#, r.sink)
    #expect(h.finished)
}

@Test func openAISendsNothingMoreWithoutSpeech() {
    var h = OpenAI.Handler(chunker: Chunker(rate: 24_000, threshold: -45, silenceMs: 500, maxSeconds: 15))
    #expect(h.audio(quiet).count == 1)
    #expect(h.end().isEmpty && h.finished)
}

@Test func openAIErrors() throws {
    let r = Recorder()
    var h = OpenAI.Handler()
    _ = try h.message(#"{"type":"error","error":{"code":"rate_limit","message":"slow down"}}"#, r.sink)
    #expect(r.warnings == ["OpenAI：slow down"])
    #expect(throws: STTError("bad key")) { try h.message(#"{"type":"error","error":{"code":"invalid_api_key","message":"bad key"}}"#, r.sink) }
    #expect(throws: STTError("bad delay")) {
        try h.message(#"{"type":"error","error":{"param":"session.audio.input.transcription.delay","message":"bad delay"}}"#, r.sink)
    }
}

@Test func openAIServerFindsThePauses() {
    let m = OpenAI().session(settings("gpt-4o-transcribe", ["language": "zh", "keywords": ["x"], "delay": "low"]))
    #expect(m == ["type": "session.update", "session": ["type": "transcription", "audio": ["input": [
        "format": ["type": "audio/pcm", "rate": 24000],
        "transcription": ["model": "gpt-4o-transcribe", "language": "zh"],
        "turn_detection": ["type": "server_vad", "threshold": 0.5, "prefix_padding_ms": 300, "silence_duration_ms": 500],
        "noise_reduction": .null,
    ]]]])
    #expect(OpenAI.turns(settings("gpt-4o-transcribe", ["turn_detection": "semantic_vad"])) == .semantic)
    #expect(OpenAI.turns(settings("gpt-4o-transcribe", ["turn_detection": "client"])) == .local)
}

@Test func openAILiveModel() {
    let s = settings("gpt-live-transcribe", ["language": "en", "turn_detection": "server_vad", "noise_reduction": "near_field", "prompt": " names ", "keywords": ["Hark"]])
    let input = OpenAI().session(s)["session"]["audio"]["input"]
    #expect(input["transcription"] == ["model": "gpt-live-transcribe", "languages": ["en"], "prompt": "names", "keywords": ["Hark"], "delay": "medium"])
    // Has to be there: leaving it out means the server's default.
    #expect(input.object?["turn_detection"] == .null)
    #expect(input["noise_reduction"] == ["type": "near_field"])
    #expect(OpenAI.turns(s) == .local)
}

@Test func openAIFieldsFollowTheModel() {
    func keys(_ model: String) -> Set<String> { Set(OpenAI().fields(settings(model)).map(\.key)) }
    #expect(keys("gpt-live-transcribe").isSuperset(of: ["prompt", "keywords", "delay"]))
    #expect(keys("gpt-transcribe").isSuperset(of: ["prompt", "keywords"]) && !keys("gpt-transcribe").contains("delay"))
    #expect(keys("gpt-realtime-whisper").isDisjoint(with: ["prompt", "keywords", "delay"]))
}

@Test func openAISettlesInTheOrderSaid() throws {
    let r = Recorder()
    var h = OpenAI.Handler()
    for id in ["a", "b"] { _ = try h.message(#"{"type":"input_audio_buffer.committed","item_id":"\#(id)"}"#, r.sink) }
    func complete(_ id: String, _ text: String) throws {
        _ = try h.message(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"\#(id)","transcript":"\#(text)"}"#, r.sink)
    }
    try complete("b", "second")
    #expect(r.finals.isEmpty && r.interim == "second")
    try complete("a", "first")
    #expect(r.finals == ["first", "second"] && r.interim == "")
}
