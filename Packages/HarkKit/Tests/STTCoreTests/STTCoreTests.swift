import Foundation
import STTTesting
import Testing
@testable import STTCore

// MARK: Cutting audio

@Test func cutsAtSilence() {
    var c = Chunker(rate: 16_000, threshold: -40, silenceMs: 500, maxSeconds: 15)
    let quiet = [Int16](repeating: 0, count: 800)
    let chunks = Array(repeating: quiet, count: 10) + Array(repeating: tone(800), count: 20) + Array(repeating: quiet, count: 20)
    let clips = chunks.compactMap { c.push($0) }
    #expect(clips.count == 1)
    // 0.3 s before the speech, 1 s of it, and 0.2 s after.
    #expect(clips.first?.count == 24_000)
}

@Test func splitsLongSpeech() {
    var c = Chunker(rate: 16_000, threshold: -40, silenceMs: 500, maxSeconds: 2)
    let clips = (0..<100).compactMap { _ in c.push(tone(800)) }
    #expect(clips.count == 2)
    #expect(c.flush()?.count == 16_000)
    #expect(clips.map(\.count).reduce(0, +) == 64_000, "nothing lost between pieces")
}

@Test func ignoresClicks() {
    var c = Chunker(rate: 16_000, threshold: -40, silenceMs: 300, maxSeconds: 15)
    #expect(c.push(tone(800)) == nil)
    for _ in 0..<10 { #expect(c.push([Int16](repeating: 0, count: 800)) == nil) }
    #expect(c.flush() == nil)
}

@Test func wavHeader() {
    let w = wav([0, 1, -2], rate: 16_000)
    #expect(w.count == 50 && w.prefix(4) == Data("RIFF".utf8) && w.suffix(6) == Data([0, 0, 1, 0, 0xFE, 0xFF]))
}

@Test func clipsComeOutInOrder() async throws {
    let quiet = Array(repeating: [Int16](repeating: 0, count: 800), count: 20)
    let audio = AudioFeed.holding(Array(repeating: tone(800), count: 10) + quiet + Array(repeating: tone(800), count: 40) + quiet)
    let r = Recorder()
    var s = Settings()
    s.fill(Chunked.fields)
    try await Chunked.run(s, audio, r.sink) { file in
        // The later, longer clip finishes first.
        try await Task.sleep(for: .milliseconds(file.count > 40_000 ? 5 : 60))
        return file.count > 40_000 ? "long" : "short"
    }
    #expect(r.finals == ["short", "long"])
}

@Test func onlyHopelessClipErrorsStop() async throws {
    let audio = { AudioFeed.holding(Array(repeating: tone(800), count: 10)) }
    var s = Settings()
    s.fill(Chunked.fields)
    let r = Recorder()
    try await Chunked.run(s, audio(), r.sink) { _ in throw StatusError(429, "") }
    #expect(r.warnings.count == 1)
    await #expect(throws: StatusError.self) { try await Chunked.run(s, audio(), r.sink) { _ in throw StatusError(401, "") } }
}

// MARK: Text

@Test func joinsByScript() {
    var j = Joiner()
    for t in ["你好。", "我想", "run tests", "一下", "OK?"] { j.add(t) }
    #expect(j.text == "你好。我想 run tests 一下 OK?")
    #expect(Joiner.join("world", ".") == "world." && Joiner.join("是", "，對") == "是，對" && Joiner.join("안녕", "하세요") == "안녕 하세요")
}

@Test func holdsPiecesUntilTheSentenceEnds() {
    let r = Recorder()
    var p = Phrases()
    p.push("Hel", r.sink)
    p.push("lo", r.sink)
    #expect(r.finals.isEmpty && p.with(" wor") == "Hello wor")
    p.push(" world.", r.sink)
    #expect(r.finals == ["Hello world."])
}

// MARK: Data

@Test func jsonKeepsTypes() throws {
    let v = try JSON(parsing: #"{"a":[1,1.5,true,null,"x"],"b":{"c":0}}"#)
    #expect(v["a"] == [.int(1), .double(1.5), .bool(true), .null, "x"])
    #expect(v["b"]["c"].int == 0 && v["b"]["c"].bool == nil)
    #expect(v["no"][3]["way"].isNull)
    #expect(try JSON(parsing: v.text) == v)
    var m: JSON = [:]
    m["x"]["y"] = "z"
    #expect(m.text == #"{"x":{"y":"z"}}"#)
}

@Test func readsErrorMessages() {
    #expect(StatusError(401, #"{"error":{"message":"bad key"}}"#).localizedDescription == "HTTP 401，請檢查 API key（bad key）")
    #expect(StatusError(500, "").localizedDescription == "HTTP 500")
    #expect(StatusError(404, #"{"detail":{"message":"no such model"}}"#).message == "no such model")
    #expect(StatusError(502, "<html>Bad gateway</html>").message == "")
}

@Test func escapesQueries() {
    #expect(HTTP.url("wss://x/y", [("k", "a b&c+d/中")]) == "wss://x/y?k=a%20b%26c%2Bd%2F%E4%B8%AD")
    #expect(HTTP.url("wss://x/y?a=1", [("b", "2"), ("b", "3")]) == "wss://x/y?a=1&b=2&b=3")
}

@Test func fillsSettings() {
    var s = Settings(["n": "wrong type", "keep": 3.5])
    s.fill([.int("n", "", "", default: 5, 0...9, step: 1), .double("keep", "", "", default: 1, 0...9, step: 1), .tags("t", "", "")])
    #expect(s.int("n") == 5 && s.double("keep") == 3.5 && s.list("t") == [])
    #expect(Settings.parseTags("a, b，c、 ,d") == ["a", "b", "c", "d"])
}

@Test func languageNames() {
    #expect(Languages.iso.first?.value == "" && Languages.iso.count == 43)
    #expect(Languages.deepgramNova3.count == 86 && Languages.speechmatics.count == 62)
    #expect(Languages.name("ja") == "日文")
    #expect(Languages.speechmatics.allSatisfy { $0.label != $0.value }, "\(Languages.speechmatics.filter { $0.label == $0.value })")
}

// MARK: Audio feed

@Test func feedOutlivesACancelledReader() async {
    let f = AudioFeed()
    let first = Task { await f.next() }
    try? await Task.sleep(for: .milliseconds(20))
    first.cancel()
    #expect(await first.value == nil)
    f.push([1])
    f.push([2])
    f.finish()
    f.push([3])
    #expect(await f.next() == [1])
    #expect(!f.isFinished)
    #expect(await f.next() == [2])
    #expect(await f.next() == nil)
    #expect(f.isFinished)
}

// MARK: Streaming

private struct Echo: StreamHandler {
    mutating func end() -> [Frame] { [.text("end")] }
    mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
        if text == "bye" { return .done }
        sink.final(text)
        return .more
    }
    var drainTimeout: Duration { .milliseconds(200) }
}

private struct EchoProvider: STTProvider {
    let id = "echo", name = "Echo"
    let environmentKey: String? = nil
    let url: String
    func fields(_ s: Settings) -> [Field] { [] }
    func testKey(_ s: Settings) async throws {}
    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let w = try await WebSocket.connect(url, headers: ["Authorization": "Token x"])
        sink.connected()
        try await w.stream(audio, Echo(), sink)
    }
}

@Test func streamsAndWaitsForTheLastResult() async throws {
    let server = try await FakeServer { _, f in
        f == .text("end") ? .init(["last", "bye"]) : .init(["got it"])
    }
    let r = Recorder()
    await transcribe(EchoProvider(url: server.url), Settings(), .holding([[1, 2], [3]]), r.sink)
    #expect(r.events == [.connected, .final("got it"), .final("got it"), .final("last"), .ended(nil)])
    #expect(server.frames == [.pcm([1, 2]), .pcm([3]), .text("end")])
    #expect(server.headers.first?["authorization"] == "Token x")
}

@Test func givesUpWaitingWhenNothingComes() async throws {
    let server = try await FakeServer { _, _ in .init() }
    let r = Recorder()
    let began = ContinuousClock.now
    await transcribe(EchoProvider(url: server.url), Settings(), .holding([]), r.sink)
    #expect(r.events == [.connected, .ended(nil)])
    #expect(ContinuousClock.now - began < .seconds(2))
}

@Test func reconnectsWithoutLosingWaitingAudio() async throws {
    let server = try await FakeServer { n, f in
        if n == 0 { return .init(close: (1011, "restart")) }
        return f == .text("end") ? .init(["bye"]) : .init(["heard"])
    }
    let feed = AudioFeed()
    let r = Recorder()
    let run = Task { await transcribe(EchoProvider(url: server.url), Settings(), feed, r.sink, retryDelay: .milliseconds(50)) }
    feed.push([1])
    try await Task.sleep(for: .milliseconds(30))
    while !r.events.contains(.info("連線中斷，正在重新連線（1/3）…")) { try await Task.sleep(for: .milliseconds(5)) }
    feed.push([2])
    feed.finish()
    await run.value
    #expect(r.finals == ["heard"])
    #expect(r.events.filter { [.connected, .disconnected].contains($0) } == [.connected, .disconnected, .connected])
    #expect(server.frames.contains(.pcm([2])))
}

@Test func saysWhyTheServerClosed() async throws {
    let server = try await FakeServer { _, _ in .init(close: (4001, "bad model")) }
    let w = try await WebSocket.connect(server.url)
    try await w.send(.text("x"))
    await #expect(throws: ClosedError(code: 4001, reason: "bad model")) { try await w.receive() }
}

@Test func refusedAndUnreachable() async throws {
    let server = try await FakeServer(refuse: true) { _, _ in .init() }
    // This server says nothing when it refuses; real ones answer at once.
    await #expect(throws: STTError("連線逾時。")) { try await WebSocket.connect(server.url, timeout: .milliseconds(200)) }
    await #expect(throws: (any Error).self) { try await WebSocket.connect("ws://127.0.0.1:9") }
    await #expect(throws: STTError("網址不正確：nonsense")) { try await WebSocket.connect("nonsense") }
}

@Test(.timeLimit(.minutes(1))) func waitingForTheSessionTimesOut() async throws {
    let server = try await FakeServer { _, _ in .init() }
    let w = try await WebSocket.connect(server.url)
    let began = ContinuousClock.now
    await #expect(throws: STTError("等不到伺服器開始。")) { try await w.wait(timeout: .milliseconds(200)) { _ in true } }
    #expect(ContinuousClock.now - began < .seconds(2))
}

@Test func cancellingEndsQuietly() async throws {
    let server = try await FakeServer { _, _ in .init() }
    let r = Recorder()
    let run = Task { await transcribe(EchoProvider(url: server.url), Settings(), AudioFeed(), r.sink) }
    while r.events.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    run.cancel()
    await run.value
    #expect(r.events == [.connected, .ended(nil)])
}

// MARK: Endings
// A prompt is often one sentence, so most of what can go wrong does so after
// the audio has already ended.

@Test func refusalAfterTheEndIsAnError() async throws {
    let server = try await FakeServer { _, f in f == .text("end") ? .init(close: (4003, "no credit")) : .init() }
    let r = Recorder()
    await transcribe(EchoProvider(url: server.url), Settings(), .holding([[1]]), r.sink)
    #expect(r.events == [.connected, .ended("Echo：伺服器關閉了連線（4003）：no credit")])
}

@Test func refusalDuringTheBurstSaysWhy() async throws {
    let server = try await FakeServer { _, _ in .init(close: (4003, "no credit")) }
    let r = Recorder()
    await transcribe(EchoProvider(url: server.url), Settings(), .holding(Array(repeating: tone(8000), count: 60)), r.sink)
    #expect(r.events.last == .ended("Echo：伺服器關閉了連線（4003）：no credit"))
}

@Test(.timeLimit(.minutes(1))) func aDeadLineDoesNotHoldItUp() async throws {
    let server = try await FakeServer(deaf: true) { _, _ in .init() }
    let r = Recorder()
    let began = ContinuousClock.now
    await transcribe(EchoProvider(url: server.url), Settings(), .holding(Array(repeating: tone(16_000), count: 400)), r.sink)
    #expect(ContinuousClock.now - began < .seconds(5))
    guard case .ended(let error)? = r.events.last else { Issue.record("not ended"); return }
    #expect(error != nil)
}

@Test(.timeLimit(.minutes(1))) func cancellingFreesABlockedLine() async throws {
    let server = try await FakeServer(deaf: true) { _, _ in .init() }
    let feed = AudioFeed()
    for _ in 0..<400 { feed.push(tone(16_000)) }
    let run = Task { await transcribe(EchoProvider(url: server.url), Settings(), feed, Recorder().sink) }
    try await Task.sleep(for: .milliseconds(400))
    let began = ContinuousClock.now
    run.cancel()
    await run.value
    #expect(ContinuousClock.now - began < .seconds(2))
}

/// What a broken connection didn't take goes to the next one, also when the
/// speaker has stopped already.
@Test func unsentAudioSurvivesADrop() async throws {
    let server = try await FakeServer { n, f in
        if n == 0 { return .init(close: (1011, "")) }
        return f == .text("end") ? .init(["all of it", "bye"]) : .init()
    }
    let chunks = (0..<300).map { i in [Int16](repeating: Int16(i), count: 8000) }
    let r = Recorder()
    await transcribe(EchoProvider(url: server.url), Settings(), .holding(chunks), r.sink, retryDelay: .milliseconds(20))
    #expect(r.finals == ["all of it"] && r.events.last == .ended(nil))
    let got = server.frames.compactMap { if case .binary(let d) = $0 { Int(d[0]) | Int(d[1]) << 8 } else { nil } }
    // The few under way when it broke are gone; none after them may be.
    #expect(got.last == 299 && got.sorted() == got && got.count > 250, "\(got.count)")
}

private struct Quiet: StreamHandler {
    var settled = false
    var quietPeriod: Duration? { settled ? .milliseconds(150) : nil }
    mutating func end() -> [Frame] { settled = true; return [.text("end")] }
    mutating func message(_ text: String, _ sink: EventSink) throws -> Flow { sink.final(text); return .more }
}

@Test func waitsForQuietWhenNothingMarksTheLast() async throws {
    let server = try await FakeServer { _, f in f == .text("end") ? .init(["one", "two"]) : .init() }
    let r = Recorder()
    let began = ContinuousClock.now
    try await WebSocket.connect(server.url).stream(.holding([[1]]), Quiet(), r.sink)
    #expect(r.finals == ["one", "two"] && ContinuousClock.now - began < .seconds(2))
}

private struct Unsettled: StreamHandler {
    mutating func end() -> [Frame] { [.text("end")] }
    mutating func message(_ text: String, _ sink: EventSink) throws -> Flow { sink.interim(text); return .more }
    var drainTimeout: Duration { .milliseconds(200) }
}

@Test func saysWhenTheLastWordsMayBeMissing() async throws {
    let server = try await FakeServer { _, f in f == .text("end") ? .init(["half a sen"]) : .init() }
    let w = try await WebSocket.connect(server.url)
    await #expect(throws: STTError("等不到最後的結果，文字可能不完整。")) { try await w.stream(.holding([[1]]), Unsettled(), Recorder().sink) }
}

@Test(.timeLimit(.minutes(1))) func hopelessClipStopsAtOnce() async throws {
    var s = Settings()
    s.fill(Chunked.fields)
    let feed = AudioFeed()
    let clips = Locked(0)
    for _ in 0..<10 { feed.push(tone(800)) }
    for _ in 0..<20 { feed.push([Int16](repeating: 0, count: 800)) }
    // The feed stays open: the speaker hasn't stopped.
    await #expect(throws: StatusError.self) {
        try await Chunked.run(s, feed, Recorder().sink) { _ in clips.with { $0 += 1 }; throw StatusError(400, "") }
    }
    #expect(clips.with { $0 } == 1)
}

@Test func keepsAShortLastWord() {
    var c = Chunker(rate: 16_000, threshold: -40, silenceMs: 500, maxSeconds: 2)
    for _ in 0..<4 { _ = c.push(tone(800)) }
    #expect(c.flush()?.count == 3200, "0.2 s, then stopped")
    var long = Chunker(rate: 16_000, threshold: -40, silenceMs: 500, maxSeconds: 2)
    #expect((0..<43).compactMap { _ in long.push(tone(800)) }.count == 1)
    #expect(long.flush()?.count == 2400, "the end of a sentence cut for its length")
}
