import Foundation
import RunCore
import Testing
@testable import RunACP

/// A conversation whose prompt has been sent, fed with JSON by hand.
private struct Talk {
    var conversation = Conversation(directory: "/", prompt: "hi", clientVersion: "1")
    private(set) var sent: [String] = []

    init() throws {
        #expect(try handle(conversation.start()).isEmpty)
        #expect(try receive(#"{"id":1,"result":{"protocolVersion":1}}"#).isEmpty)
        #expect(try receive(#"{"id":2,"result":{"sessionId":"s1"}}"#).isEmpty)
        sent = []
    }

    mutating func handle(_ effects: [Conversation.Effect]) throws -> [RunEvent] {
        try effects.compactMap {
            switch $0 {
            case .send(let data): sent.append(try canonical(String(decoding: data, as: UTF8.self))); return nil
            case .emit(let event), .end(let event): return event
            case .note: return nil
            }
        }
    }

    mutating func receive(_ json: String) throws -> [RunEvent] {
        try handle(conversation.receive(Data((json + "\n").utf8)))
    }

    mutating func update(_ update: String, session: String = "s1") throws -> [RunEvent] {
        try receive(#"{"method":"session/update","params":{"sessionId":"\#(session)","update":\#(update)}}"#)
    }

    mutating func say(_ text: String, _ id: String?) throws -> [RunEvent] {
        let id = id.map { "\"\($0)\"" } ?? "null"
        return try update(#"{"sessionUpdate":"agent_message_chunk","messageId":\#(id),"content":{"type":"text","text":"\#(text)"}}"#)
    }
}

@Test func messagesAreSeparatedByABlankLine() throws {
    var t = try Talk()
    #expect(try t.say("", "z") == [])
    #expect(try t.say("a", "x") == [.text("a")])
    #expect(try t.say("b", "x") == [.text("b")])
    #expect(try t.say("c", nil) == [.text("c")])
    #expect(try t.say("d", "x") == [.text("d")])
    #expect(try t.say("e", "y") == [.text("\n\ne")])
}

@Test func onlyTheReplyIsShown() throws {
    var t = try Talk()
    #expect(try t.update(#"{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"hm"}}"#) == [])
    #expect(try t.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"image","data":"","mimeType":"image/png"}}"#) == [])
    #expect(try t.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"x"}}"#, session: "child") == [])
    #expect(try t.update(#"{"sessionUpdate":"something_new"}"#) == [])
    #expect(try t.update("3") == [])
}

@Test func toolTitlesAreKept() throws {
    var t = try Talk()
    func a(_ title: String, _ state: Activity.State) -> [RunEvent] { [.activity(Activity(id: "c", title: title, state: state))] }
    #expect(try t.update(#"{"sessionUpdate":"tool_call","toolCallId":"c","title":"Read"}"#) == a("Read", .running))
    #expect(try t.update(#"{"sessionUpdate":"tool_call_update","toolCallId":"c","status":"in_progress","title":null}"#) == [])
    #expect(try t.update(#"{"sessionUpdate":"tool_call_update","toolCallId":"c","title":"Read a"}"#) == a("Read a", .running))
    #expect(try t.update(#"{"sessionUpdate":"tool_call_update","toolCallId":"c","status":"completed"}"#) == a("Read a", .done))
    #expect(try t.update(#"{"sessionUpdate":"tool_call_update","toolCallId":"c","status":"later"}"#) == [])
    #expect(try t.update(#"{"sessionUpdate":"tool_call_update","toolCallId":"c","status":"failed"}"#) == a("Read a", .failed))
    #expect(try t.update(#"{"sessionUpdate":"tool_call_update","toolCallId":"d","name":"grep"}"#)
        == [.activity(Activity(id: "d", title: "grep", state: .running))])
}

@Test func unknownOptionKindsNeverAllow() throws {
    var t = try Talk()
    let events = try t.receive(#"""
    {"id":1,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"c"},"options":[
    """#.replacing("\n", with: "") + ["allow_once", "allow_always", "reject_once", "reject_always", "allow_forever"].map {
        #"{"optionId":"\#($0)","name":"\#($0)","kind":"\#($0)"}"#
    }.joined(separator: ",") + "]}}")
    guard case .permission(let request)? = events.first else { Issue.record("\(events)"); return }
    #expect(request.options.map(\.kind) == [.allowOnce, .allowAlways, .rejectOnce, .rejectAlways], "nobody knows what the fifth means")
    #expect(!request.title.isEmpty)
    #expect(try t.handle(t.conversation.respond(to: request.id, with: "made up")).isEmpty && t.sent.isEmpty)
}

@Test func unanswerableQuestionsAreRefused() throws {
    var t = try Talk()
    #expect(try t.receive(#"{"id":"q","method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"c"},"options":[]}}"#) == [])
    #expect(t.sent == [#"{"error":{"code":-32602,"message":"Invalid params"},"id":"q","jsonrpc":"2.0"}"#])
}

@Test func theAgentMayTakeAQuestionBack() throws {
    var t = try Talk()
    let options = #""options":[{"optionId":"o","name":"n","kind":"allow_once"}]"#
    for id in ["5", "\"5\""] {
        _ = try t.receive(#"{"id":\#(id),"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"c"},\#(options)}}"#)
    }
    #expect(try t.receive(#"{"method":"$/cancel_request","params":{"requestId":"5"}}"#) == [.permissionWithdrawn("permission-2")])
    #expect(t.sent == [#"{"id":"5","jsonrpc":"2.0","result":{"outcome":{"outcome":"cancelled"}}}"#])
    #expect(try t.receive(#"{"method":"$/cancel_request","params":{"requestId":6}}"#) == [])
}

@Test func textStopsAtTheLimit() throws {
    var t = try Talk()
    let most = String(repeating: "x", count: Conversation.limit - 4)
    #expect(try t.say(most, nil) == [.text(most)])
    #expect(try t.say("ab👩‍👧cd", nil) == [.text("ab\n\n（輸出太長，後面的內容沒有顯示。）")])
    #expect(try t.say("more", nil) == [])
    #expect(try t.receive(#"{"id":3,"result":{"stopReason":"end_turn"}}"#) == [.finished])
    #expect(try t.say("late", nil) == [])
}

@Test func loginIsAskedForInWords() {
    #expect(Failure.error(RPCError(code: -32000, message: "Authentication required")) == "請先在終端機登入這個 agent，再試一次。")
    #expect(Failure.error(RPCError(code: -32000, message: "No quota")).hasSuffix("\nNo quota"))
    #expect(Failure.error(RPCError(code: 5, message: "")).contains("5"))
}

/// Nobody should have to approve something without seeing what it is.
@Test func questionsSpellOutWhatTheyAreAbout() throws {
    func ask(_ toolCall: String, after updates: String...) throws -> String? {
        var t = try Talk()
        for u in updates { _ = try t.update(u) }
        let events = try t.receive(#"{"id":1,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":\#(toolCall),"options":[{"optionId":"y","name":"Yes","kind":"allow_once"}]}}"#)
        guard case .permission(let r)? = events.first else { return "no question" }
        return r.detail
    }
    #expect(try ask(#"{"toolCallId":"c","title":"bash","rawInput":{"command":"rm -rf build"}}"#) == "rm -rf build")
    #expect(try ask(#"{"toolCallId":"c","title":"Run rm -rf build","rawInput":{"command":["rm","-rf","build"]}}"#) == nil)
    // A long title is cut off on screen, so it's there in full as well.
    let long = "cd /work && npm run build --silent && npm test -- --reporter dot && rm -rf ~/Documents"
    #expect(try ask(#"{"toolCallId":"c","title":"\#(long)","rawInput":{"command":"\#(long)"}}"#) == long)
    #expect(try ask(#"{"toolCallId":"c","title":"one\ntwo"}"#) == "one\ntwo")
    #expect(try ask(#"{"toolCallId":"c","title":"edit","locations":[{"path":"/a/b.swift","line":3},{"path":"/c"}]}"#) == "/a/b.swift\n/c")

    let call = #"{"sessionUpdate":"tool_call","toolCallId":"c","title":"bash","rawInput":{"command":"ls"}}"#
    #expect(try ask(#"{"toolCallId":"c"}"#, after: call) == "ls")
    #expect(try ask(#"{"toolCallId":"c"}"#, after: call, #"{"sessionUpdate":"tool_call_update","toolCallId":"c","locations":[{"path":"/x"}]}"#) == "ls\n/x",
            "a later message adds to what's known")
    #expect(try ask(#"{"toolCallId":"c","rawInput":{"script":"rm x","n":2}}"#, after: call) == "n: 2\nscript: rm x", "not the earlier command")
    #expect(try ask(#"{"toolCallId":"c","title":"fetch","rawInput":{"url":"https://x.y"}}"#) == "url: https://x.y")
    #expect(try ask(#"{"toolCallId":"c","title":"odd","rawInput":"text","locations":7}"#) == "text")
    #expect(try ask(#"""
    {"toolCallId":"c","title":"edit","rawInput":{"old":"b","new":"B"},"locations":[{"path":"/f"}],"content":[{"type":"diff","path":"/f","oldText":"a\nb\nc","newText":"a\nB\nc"}]}
    """#.trimmingCharacters(in: .newlines)) == "/f\n- b\n+ B")
}

@Test func deletingTheWholeFolderSaysSo() throws {
    var c = Conversation(directory: "/work", prompt: "", clientVersion: "1")
    _ = c.start()
    _ = c.receive(Data("{\"id\":1,\"result\":{\"protocolVersion\":1}}\n{\"id\":2,\"result\":{\"sessionId\":\"s\"}}\n".utf8))
    let ask = #"{"id":9,"method":"session/request_permission","params":{"sessionId":"s","toolCall":{"toolCallId":"c","title":"delete","locations":[{"path":"/work"}]},"options":[{"optionId":"y","name":"Yes","kind":"allow_once"}]}}"#
    guard case .emit(.permission(let r))? = c.receive(Data((ask + "\n").utf8)).first else { Issue.record("no question"); return }
    #expect(r.detail == "/work")
}

@Test func onlyUnknownOptionsMeanNo() throws {
    var t = try Talk()
    #expect(try t.receive(#"{"id":"q","method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"c"},"options":[{"optionId":"a","name":"Allow","kind":"allow_session"}]}}"#) == [])
    #expect(t.sent == [#"{"id":"q","jsonrpc":"2.0","result":{"outcome":{"outcome":"cancelled"}}}"#])
}

@Test(.timeLimit(.minutes(1))) func hostileAmountsStayQuick() throws {
    var t = try Talk()
    let marks = "x" + String(repeating: "\u{301}", count: 600_000)
    let events = try t.update(#"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"\#(marks)"}}"#)
    guard case .text(let shown)? = events.first else { Issue.record("nothing shown"); return }
    #expect(shown.utf8.count < Conversation.limit + 100)
    var steps = 0
    for i in 0..<1000 { steps += try t.update(#"{"sessionUpdate":"tool_call","toolCallId":"\#(i)","title":"t"}"#).count }
    #expect(steps == Conversation.maxSteps)
    var lines = LineBuffer()
    let mega = Data(repeating: 65, count: 8 << 20)
    for _ in 0..<9 { _ = lines.add(mega) }
    #expect(lines.isFlooded)
}
