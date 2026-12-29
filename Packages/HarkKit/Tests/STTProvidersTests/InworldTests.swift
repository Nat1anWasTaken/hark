import STTCore
import STTTesting
import Testing
@testable import STTProviders

private func settings(_ p: Inworld) -> Settings {
    var s = p.filled(Settings())
    s[Field.apiKey] = "a2V5"
    return s
}

@Test func inworldSession() async throws {
    let server = try await FakeServer { _, f in
        switch f {
        case .binary: .init([
            #"{"result":{"usage":{"transcribedAudioMs":100}}}"#,
            #"{"result":{"transcription":{"transcript":"Please open","isFinal":false}}}"#,
        ])
        case .text(#"{"closeStream":{}}"#): .init([
            #"{"result":{"transcription":{"transcript":"Please open the door.","isFinal":true}}}"#,
            #"{"result":{"usage":{"transcribedAudioMs":2400}}}"#,
        ], close: (1000, ""))
        default: .init()
        }
    }
    let p = Inworld(endpoint: server.url), s = settings(p), feed = AudioFeed(), r = Recorder()
    let run = Task { await transcribe(p, s, feed, r.sink) }
    feed.push([1, 2])
    while r.interim.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    feed.finish()
    await run.value
    #expect(r.events == [.connected, .interim("Please open"), .final("Please open the door."), .ended(nil)])
    #expect(server.frames == [.json(Inworld.config(s)), .pcm([1, 2]), .text(#"{"closeStream":{}}"#)])
    #expect(server.headers.first?["authorization"] == "Basic a2V5")
}

@Test func inworldErrorsStopTheSession() {
    var h = Inworld.Handler()
    #expect(throws: STTError("Invalid authorization credentials")) {
        try h.message(#"{"error":{"code":16, "message":"Invalid authorization credentials"}}"#, Recorder().sink)
    }
}

/// How it answers the settings of a session that ends at once.
@Test(arguments: [
    (FakeServer.Reply([#"{"result":{"usage":{}}}"#]), nil),
    (.init(close: (1000, "")), nil),
    (.init([#"{"error":{"code":16,"message":"bad key"}}"#]), "bad key"),
    (.init(close: (1008, "bad key")), "伺服器關閉了連線（1008）：bad key"),
] as [(FakeServer.Reply, String?)]) func inworldKeyTest(reply: FakeServer.Reply, problem: String?) async throws {
    let server = try await FakeServer { _, f in f == .text(#"{"closeStream":{}}"#) ? reply : .init() }
    let p = Inworld(endpoint: server.url)
    var found: String?
    do { try await p.testKey(settings(p)) } catch { found = error.localizedDescription }
    #expect(found == problem)
}

@Test func inworldConfig() {
    var s = Inworld().filled(Settings())
    let c = Inworld.config(s)
    #expect(c["audioProtocol"] == "BINARY")
    #expect(c["transcribeConfig"]["sampleRateHertz"] == 16000 && c["transcribeConfig"]["enableSpeakerDiarization"] == false)
    #expect(c["transcribeConfig"]["inworldSttV1Config"]["maxTurnSilence"] == 768)
    #expect(c["transcribeConfig"]["language"].isNull && c["transcribeConfig"]["prompts"].isNull)
    s["language"] = "zh"
    s["prompts"] = ["Hark"]
    #expect(Inworld.config(s)["transcribeConfig"]["language"] == "zh" && Inworld.config(s)["transcribeConfig"]["prompts"] == ["Hark"])
}

@Test func inworldIsNotDoneAtATotal() throws {
    let r = Recorder()
    var h = Inworld.Handler()
    _ = h.end()
    #expect(try h.message(#"{"result":{"usage":{"transcribedAudioMs":1000}}}"#, r.sink) == .more)
    #expect(try h.message(#"{"result":{"transcription":{"transcript":"Yes.","isFinal":true}}}"#, r.sink) == .more)
    #expect(r.finals == ["Yes."])
}
