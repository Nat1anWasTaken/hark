import STTCore
import STTTesting
import Testing
@testable import STTProviders

@Test func alibabaSession() async throws {
    let server = try await FakeServer { _, f in
        guard case .text(let t) = f else {
            return .init([
                #"{"header":{"event":"result-generated"},"payload":{"output":{"sentence":{"begin_time":170,"end_time":null,"text":"OK, got","sentence_end":false}}}}"#,
                #"{"header":{"event":"result-generated"},"payload":{"output":{"sentence":{"heartbeat":true}}}}"#,
                #"{"header":{"task_id":"t","event":"result-generated","attributes":{}},"payload":{"output":{"sentence":{"begin_time":170,"end_time":920,"text":"OK, got it.","heartbeat":false,"sentence_end":true,"sentence_id":1},"stash":{"text":"然後"}},"usage":{"duration":3}}}"#,
            ])
        }
        return .init([t.contains("run-task") ? #"{"header":{"event":"task-started"}}"# : #"{"header":{"event":"task-finished"},"payload":{}}"#])
    }
    let r = Recorder()
    try await Alibaba.session(.connect(server.url), Alibaba().filled(Settings()), .holding([[1, 2]]), r.sink)
    #expect(r.events == [.connected, .interim("OK, got"), .final("OK, got it."), .interim("然後"), .interim("")])
    guard case .text(let first) = server.frames.first, case .text(let last) = server.frames.last else { return #expect(Bool(false)) }
    let task = try JSON(parsing: first)["header"]["task_id"]
    #expect(task.string?.count == 32)
    #expect(try JSON(parsing: last) == ["header": ["action": "finish-task", "task_id": task, "streaming": "duplex"], "payload": ["input": [:]]])
    #expect(server.frames.count == 3 && server.frames[1] == .pcm([1, 2]))
}

@Test func alibabaShowsTheNextSentenceToo() throws {
    let r = Recorder()
    var h = Alibaba.Handler(task: "t")
    _ = try h.message(#"{"header":{"event":"result-generated"},"payload":{"output":{"sentence":{"text":"好的。","sentence_end":false},"stash":{"text":"然後"}}}}"#, r.sink)
    #expect(r.interim == "好的。然後")
    #expect(throws: STTError("request timeout after 23 seconds.（CLIENT_ERROR）")) {
        try h.message(#"{"header":{"event":"task-failed","error_code":"CLIENT_ERROR","error_message":"request timeout after 23 seconds."},"payload":{}}"#, r.sink)
    }
}

@Test func alibabaStartMessage() {
    var s = Alibaba().filled(Settings())
    s["vocabulary"] = ["Kubernetes"]
    s["context"] = .string(String(repeating: "字", count: 500))
    let m = Alibaba.start(s, task: "abc")
    #expect(m["header"] == ["action": "run-task", "task_id": "abc", "streaming": "duplex"])
    #expect(m["payload"]["model"] == "qwen-audio-3.1-asr-flash-streaming")
    #expect(m["payload"]["parameters"] == ["format": "pcm", "sample_rate": 16000, "max_sentence_silence": 800, "vocabulary": ["Kubernetes": 4]])
    #expect(m["payload"]["input"]["context"][0]["content"][0]["text"].string?.count == 400)

    // Models that take neither ignore what was typed for another one.
    s["model"] = "paraformer-realtime-v2"
    s["language_hints"] = ["zh"]
    let p = Alibaba.start(s, task: "abc")["payload"]
    #expect(p["input"] == [:] && p["parameters"]["vocabulary"].isNull && p["parameters"]["language_hints"] == ["zh"])
    #expect(!Alibaba().fields(s).contains { ["vocabulary", "context"].contains($0.key) })
}

@Test func alibabaHost() {
    var s = Alibaba().filled(Settings())
    #expect(Alibaba.host(s) == "dashscope-intl.aliyuncs.com")
    s["host"] = " https://abc.ap-southeast-1.maas.aliyuncs.com/api/v1"
    #expect(Alibaba.host(s) == "abc.ap-southeast-1.maas.aliyuncs.com")
    s["host"] = " "
    #expect(Alibaba.host(s) == "dashscope-intl.aliyuncs.com")
}
