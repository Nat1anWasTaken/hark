import Foundation
import RunCore
import Testing
@testable import RunACP

private func steerMessage(_ id: Int, _ text: String) -> String {
    #"{"id":\#(id),"jsonrpc":"2.0","method":"_session/steering","params":{"_meta":{"steering":{"idleBehavior":"promptRequired"}},"prompt":[{"text":"\#(text)","type":"text"}],"sessionId":"s1"}}"#
}
private func promptMessage(_ id: Int, _ text: String) -> String {
    #"{"id":\#(id),"jsonrpc":"2.0","method":"session/prompt","params":{"prompt":[{"text":"\#(text)","type":"text"}],"sessionId":"s1"}}"#
}
private func outcome(_ id: Int, _ outcome: String) -> String { #"{"id":\#(id),"result":{"outcome":"\#(outcome)"}}"# }
private func turnOver(_ id: Int, _ reason: String = "end_turn") -> String { #"{"id":\#(id),"result":{"stopReason":"\#(reason)"}}"# }

/// A conversation whose prompt, with id 3, has been sent.
private struct Turn {
    var conversation = Conversation(directory: "/", prompt: "hi", clientVersion: "1")
    var sent: [String] = []
    private(set) var opening: [RunEvent] = []

    init(meta: String = #"{"steering":{"supported":true}}"#) throws {
        _ = conversation.start()
        _ = try receive(#"{"id":1,"result":{"protocolVersion":1,"_meta":\#(meta)}}"#)
        opening = try receive(#"{"id":2,"result":{"sessionId":"s1"}}"#)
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

    mutating func receive(_ json: String) throws -> [RunEvent] { try handle(conversation.receive(Data((json + "\n").utf8))) }
    mutating func steer(_ text: String) throws -> [RunEvent] { try handle(conversation.steer(text)) }

    mutating func say(_ text: String, _ id: String?) throws -> [RunEvent] {
        let id = id.map { "\"\($0)\"" } ?? "null"
        return try receive(#"{"method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","messageId":\#(id),"content":{"type":"text","text":"\#(text)"}}}}"#)
    }

    mutating func tool(_ id: String) throws -> [RunEvent] {
        try receive(#"{"method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"tool_call","toolCallId":"\#(id)","title":"t"}}}"#)
    }
}

@Test func steersJoinTheTurn() throws {
    var t = try Turn()
    #expect(t.opening == [.steerable])
    #expect(try t.steer("wait") == [])
    #expect(t.sent == [steerMessage(4, "wait")])
    #expect(try t.receive(outcome(4, "injected")) == [.steered("wait")])
    #expect(try t.receive(turnOver(3)) == [.finished])
}

@Test(arguments: ["null", "{}", "3", #"{"steering":true}"#, #"{"steering":{"supported":false}}"#, #"{"steering":{"supported":"yes"}}"#])
func agentsThatCannotBeSteeredAreLeftAlone(meta: String) throws {
    var t = try Turn(meta: meta)
    #expect(t.opening == [])
    #expect(try t.steer("x") == [.steerRefused("x", "Agent 沒有收下這句話。")])
    #expect(t.sent.isEmpty)
    #expect(try t.receive(turnOver(3)) == [.finished])
}

@Test func steersDoNotCutMessagesInHalf() throws {
    var t = try Turn()
    _ = try t.say("Hel", "a")
    _ = try t.steer("one")
    #expect(try t.receive(outcome(4, "injected")) == [])
    #expect(try t.say("lo", "a") == [.text("lo")])
    #expect(try t.say("Yes", "b") == [.steered("one"), .text("\n\nYes")])
    _ = try t.steer("two")
    #expect(try t.receive(outcome(5, "injected")) == [])
    #expect(try t.tool("c") == [.steered("two"), .activity(Activity(id: "c", title: "t", state: .running))])
    _ = try t.steer("three")
    #expect(try t.receive(outcome(6, "injected")) == [.steered("three")], "between steps")
    _ = try t.say("no id", nil)
    _ = try t.steer("four")
    #expect(try t.receive(outcome(7, "injected")) == [.steered("four")], "no telling where it ends")
    _ = try t.say("last", "z")
    _ = try t.steer("five")
    _ = try t.receive(outcome(8, "injected"))
    #expect(try t.receive(turnOver(3)) == [.steered("five"), .finished])
}

/// The turn may be over before the agent gets to the steer.
@Test func aSteerThatCameTooLateGetsItsOwnTurn() throws {
    var t = try Turn()
    _ = try t.steer("a")
    #expect(try t.receive(turnOver(3)) == [], "one is still on its way")
    #expect(try t.steer("b") == [])
    #expect(t.sent == [steerMessage(4, "a")], "there's no turn to join")
    #expect(try t.receive(outcome(4, "promptRequired")) == [.steered("a"), .steered("b")])
    #expect(t.sent.last == promptMessage(5, #"a\n\nb"#))
    #expect(try t.steer("c") == [])
    #expect(t.sent.last == steerMessage(6, "c"))
    _ = try t.receive(outcome(6, "injected"))
    #expect(try t.receive(turnOver(5)) == [.finished])
}

/// Codex says so while a plan waits for approval: the turn is still there.
@Test func aSteerIsKeptUntilTheTurnIsOver() throws {
    var t = try Turn()
    _ = try t.steer("a")
    #expect(try t.receive(outcome(4, "promptRequired")) == [])
    #expect(try t.steer("b") == [])
    #expect(t.sent == [steerMessage(4, "a")], "not past the first")
    #expect(try t.receive(turnOver(3)) == [.steered("a"), .steered("b")])
    #expect(t.sent.last == promptMessage(5, #"a\n\nb"#))
}

@Test func heldSteersKeepTheirOrder() throws {
    var t = try Turn()
    _ = try t.steer("a")
    _ = try t.steer("b")
    _ = try t.receive(outcome(4, "promptRequired"))
    _ = try t.steer("c")
    _ = try t.receive(outcome(5, "promptRequired"))
    #expect(try t.receive(turnOver(3)) == [.steered("a"), .steered("b"), .steered("c")])
}

@Test func aTakenSteerEndsWithItsTurn() throws {
    var t = try Turn()
    _ = try t.steer("a")
    #expect(try t.receive(turnOver(3)) == [])
    #expect(try t.receive(outcome(4, "injected")) == [.steered("a"), .finished])
}

@Test(arguments: [
    (#"{"id":4,"error":{"code":-32603,"message":"busy"}}"#, "Agent 沒有收下這句話。\nbusy"),
    (outcome(4, "failed"), "Agent 沒有收下這句話。"), (outcome(4, "startedNewTurn"), "Agent 沒有收下這句話。"),
    (#"{"id":4,"result":null}"#, "Agent 沒有收下這句話。"),
])
func aRefusedSteerDoesNotStopTheWork(answer: String, message: String) throws {
    var t = try Turn()
    _ = try t.steer("a")
    #expect(try t.receive(answer) == [.steerRefused("a", message)])
    #expect(try t.say("on", "m") == [.text("on")])
    #expect(try t.receive(turnOver(3)) == [.finished])
}

@Test func stoppingDoesNotWaitForSteers() throws {
    var t = try Turn()
    _ = try t.steer("a")
    _ = try t.steer("b")
    _ = try t.receive(outcome(4, "promptRequired"))
    #expect(try t.handle(t.conversation.cancel()) == [])
    #expect(try t.steer("c") == [])
    #expect(try t.receive(turnOver(3, "cancelled")) == [.finished])
    #expect(!t.sent.contains { $0.contains("session/prompt") })

    var late = try Turn()
    _ = try late.steer("a")
    _ = try late.receive(turnOver(3))
    #expect(try late.handle(late.conversation.cancel()) == [.finished], "nobody is left to answer")
}

@Test func steeringDuringAQuestionLeavesItOpen() throws {
    var t = try Turn()
    _ = try t.receive(#"{"id":9,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"c"},"options":[{"optionId":"y","name":"Yes","kind":"allow_once"}]}}"#)
    _ = try t.steer("a")
    #expect(try t.receive(outcome(4, "injected")) == [.steered("a")])
    t.sent = []
    _ = try t.handle(t.conversation.respond(to: "permission-1", with: "y"))
    #expect(t.sent.count == 1)
}

@Test(.timeLimit(.minutes(1))) func aLateSteerIsAnsweredByTheSameAgent() async throws {
    let agent = try FakeAgent("""
    reply(recv(), {"protocolVersion": 1, "_meta": {"steering": {"supported": True}}})
    reply(recv(), {"sessionId": "s1"})
    prompt = recv(); text("one", "a")
    steer = recv()
    reply(prompt, {"stopReason": "end_turn"})
    reply(steer, {"outcome": "promptRequired", "reason": "noRunningTurn"})
    prompt = recv(); text(prompt["params"]["prompt"][0]["text"], "b"); stop()
    """, handshake: false)
    defer { agent.delete() }
    let session = agent.session()
    let events = await play(session) { if $0 == .text("one") { await session.steer("two") } }
    #expect(events == [.steerable, .text("one"), .steered("two"), .text("\n\ntwo"), .finished])
    #expect(try await agent.isGone())
}
