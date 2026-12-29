import STTCore
import STTTesting
import Testing
@testable import STTProviders

@Test func metaSession() async throws {
    let server = try await FakeServer { _, f in
        guard case .text(let t) = f else {
            return .init([
                #"{"type":"speechStart","turnId":1}"#,
                #"{"type":"transcript","transcript":" hello ","final":false,"turnId":1}"#,
                #"{"type":"transcript","transcript":"hello there","final":true,"turnId":1}"#,
                #"{"type":"error","message":"slow down"}"#,
            ])
        }
        if t.contains("endStream") { return .init([#"{"type":"speechComplete","turnId":1,"transcript":"Hello there."}"#], close: (1000, "")) }
        return .init([#"{"sessionId":"voyager/duplex/2"}"#])
    }
    let p = Meta(endpoint: server.url)
    var s = p.filled(Settings())
    s[Field.apiKey] = "k"
    let r = Recorder()
    await transcribe(p, s, .holding([[1, 2]]), r.sink)
    #expect(r.events == [.connected, .interim("hello"), .interim("hello there"), .warning("Meta：slow down"), .final("Hello there."), .ended(nil)])
    #expect(server.frames == [.json(Meta.handshake(s, key: "k")), .pcm([1, 2]), .text(#"{"type":"endStream"}"#)])
}

@Test func metaRefusal() async throws {
    // As the server answers a bad key.
    let refusal = #"{"type":"error","message":"Unauthorized: the credential presented in the handshake was not accepted","sessionId":"voyager/duplex/1"}"#
    let server = try await FakeServer { _, _ in .init([refusal]) }
    let p = Meta(endpoint: server.url)
    var s = p.filled(Settings())
    s[Field.apiKey] = "k"
    await #expect(throws: STTError("連線被拒絕：Unauthorized: the credential presented in the handshake was not accepted")) { try await p.testKey(s) }
    #expect(throws: STTError(#"連線被拒絕：{"x":1}"#)) { try Meta.accepted(["x": 1]) }
}

@Test func metaHandshake() {
    var s = Meta().filled(Settings())
    #expect(Meta.handshake(s, key: "k") == [
        "authorization": ["accessToken": "Bearer k"], "audioEncoding": "PCM_16KHZ", "model": "muse-voice-transcribe-1.0",
        "mode": "ENDPOINTING", "partialMode": "CUMULATIVE",
    ])
    s["language_bias"] = Settings.parseTags("English, Mandarin Chinese")
    s["keywords"] = ["Hark"]
    let h = Meta.handshake(s, key: "k")
    #expect(h["languageBias"] == ["English", "Mandarin Chinese"] && h["keywords"] == ["Hark"])
}
