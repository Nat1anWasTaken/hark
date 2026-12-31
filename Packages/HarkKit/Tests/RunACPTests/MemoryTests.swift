import Foundation
import Launch
import RunCore
import Synchronization
import Testing
@testable import RunACP

private final class Notes: Sendable {
    private let all = Mutex<[AgentNote]>([])
    var list: [AgentNote] { all.withLock { $0 } }
    func add(_ note: AgentNote) { all.withLock { $0.append(note) } }
}

/// Answers the handshake with the given capabilities and logs each method.
private func handshake(_ capabilities: String, _ rest: String) -> String {
    """
    reply(recv(), {"protocolVersion": 1, "agentCapabilities": \(capabilities)})
    \(rest)
    """
}

private func methods(_ agent: FakeAgent) throws -> [String] {
    try agent.received.compactMap {
        (try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["method"] as? String
    }
}

@Suite(.timeLimit(.minutes(1))) struct Reopening {
    @Test func aLoadedSessionDoesNotRepeatItself() async throws {
        let agent = try FakeAgent(handshake("{\"loadSession\": True}", """
        load = recv()
        text("old answer"); update("tool_call", toolCallId="c", title="old"); reply(load, {})
        prompt = recv(); text("new"); stop()
        """), handshake: false)
        defer { agent.delete() }
        let notes = Notes()
        #expect(await play(agent.session(resuming: "s1", notes.add)) == [.text("new"), .finished])
        #expect(try methods(agent) == ["initialize", "session/load", "session/prompt"])
        #expect(notes.list == [.session("s1"), .session("s1"), .reply("new", in: "s1")], "once it's sent and once it's answered")
    }

    @Test func resumingIsPreferred() async throws {
        let agent = try FakeAgent(handshake("{\"loadSession\": True, \"sessionCapabilities\": {\"resume\": {}}}", """
        reply(recv(), {}); prompt = recv(); text("new"); stop()
        """), handshake: false)
        defer { agent.delete() }
        #expect(await play(agent.session(resuming: "s1")) == [.text("new"), .finished])
        #expect(try methods(agent) == ["initialize", "session/resume", "session/prompt"])
    }

    @Test func aLostSessionIsReplaced() async throws {
        let agent = try FakeAgent(handshake("{\"loadSession\": True}", """
        send(id=recv()["id"], error={"code": -32602, "message": "Unknown session"})
        reply(recv(), {"sessionId": "s1"}); prompt = recv(); text("fresh"); stop()
        """), handshake: false)
        defer { agent.delete() }
        let notes = Notes()
        #expect(await play(agent.session(resuming: "gone", notes.add)) == [.text("fresh"), .finished])
        #expect(try methods(agent) == ["initialize", "session/load", "session/new", "session/prompt"])
        #expect(notes.list.first == .session("s1"))
    }

    @Test func aPickedSessionIsNotReplaced() async throws {
        let agent = try FakeAgent(handshake("{\"loadSession\": True}", """
        send(id=recv()["id"], error={"code": -32602, "message": "Unknown session"}); recv()
        """), handshake: false)
        defer { agent.delete() }
        let notes = Notes()
        let events = await play(agent.session(resuming: "gone", insisting: true, notes.add))
        guard case .failed(let message)? = events.last else { Issue.record("it went on"); return }
        #expect(events.count == 1 && message.contains("Unknown session"))
        #expect(try methods(agent) == ["initialize", "session/load"])
        #expect(notes.list == [.lost("gone")])

        let unable = try FakeAgent(handshake("{}", "recv()"), handshake: false)
        defer { unable.delete() }
        #expect(await play(unable.session(resuming: "old", insisting: true)) == [.failed(Failure.cannotReopen)])
        #expect(try methods(unable) == ["initialize"])
    }

    @Test(arguments: ["{}", "{\"loadSession\": \"yes\", \"sessionCapabilities\": 3}", "{\"sessionCapabilities\": {\"resume\": None}}", "None"])
    func agentsThatCannotStartOver(capabilities: String) async throws {
        let agent = try FakeAgent(handshake(capabilities, """
        reply(recv(), {"sessionId": "s1"}); prompt = recv(); stop()
        """), handshake: false)
        defer { agent.delete() }
        #expect(await play(agent.session(resuming: "old")) == [.finished])
        #expect(try methods(agent) == ["initialize", "session/new", "session/prompt"])
    }
}

@Suite(.timeLimit(.minutes(1))) struct Recalling {
    @Test func anEarlierSessionIsShownAsItWas() async throws {
        // Resuming would be quicker, but repeats nothing.
        let agent = try FakeAgent(handshake("{\"loadSession\": True, \"sessionCapabilities\": {\"resume\": {}, \"delete\": {}}}", """
        load = recv()
        def user(t, id=None): update("user_message_chunk", content={"type": "text", "text": t}, **({"messageId": id} if id else {}))
        update("available_commands_update", availableCommands=[])
        user("fix "); user("it")
        text("Looking.", "a"); update("tool_call", toolCallId="c", title="Read", status="pending")
        update("tool_call_update", toolCallId="c", status="completed")
        text("Do", "b"); text("ne", "b"); text("Really.", "d")
        send(method="session/update", params={"sessionId": "child", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "no"}}})
        user("thanks"); text("Sure."); reply(load, {}); recv()
        """), handshake: false)
        defer { agent.delete() }
        let notes = Notes()
        #expect(await play(agent.session(nil, resuming: "s1", notes.add)) == [
            .steered("fix it"), .text("Looking."), .activity(.init(id: "c", title: "Read", state: .done)), .text("Done\n\nReally."),
            .steered("thanks"), .text("Sure."), .finished,
        ])
        #expect(try methods(agent) == ["initialize", "session/load"], "nothing is sent, and above all nothing deleted")
        #expect(notes.list == [.commands([])])
        #expect(try await agent.isGone())
    }

    @Test func itMayNotBePossible() async throws {
        let gone = try FakeAgent(handshake("{\"loadSession\": True}", """
        send(id=recv()["id"], error={"code": -32602, "message": "Unknown session"}); recv()
        """), handshake: false)
        defer { gone.delete() }
        let notes = Notes()
        #expect(await play(gone.session(nil, resuming: "s1", notes.add)) == [.failed("Unknown session")])
        #expect(notes.list == [], "it may only be for now")

        let unable = try FakeAgent(handshake("{\"sessionCapabilities\": {\"resume\": {}}}", "recv()"), handshake: false)
        defer { unable.delete() }
        #expect(await play(unable.session(nil, resuming: "s1")) == [.failed(Failure.cannotReopen)])
        #expect(try methods(unable) == ["initialize"])
    }

    @Test func ofALongOneTheEndIsKept() {
        let cut = RunEvent.text("（較早的內容沒有顯示。）\n\n")
        var replay = Replay()
        #expect(replay.events() == [])
        for i in 0..<4 { replay.hear("q\(i)", nil); replay.reply("a\(i)", nil) }
        #expect(replay.events().count == 8)
        #expect(replay.events(count: 3) == [cut, .steered("q3"), .text("a3")], "from the start of a turn")
        #expect(replay.events(bytes: 8) == [cut, .steered("q2"), .text("a2"), .steered("q3"), .text("a3")])
        replay.reply("會議", nil)
        #expect(replay.events(bytes: 4) == [cut, .text("議")])
    }
}

@Suite(.timeLimit(.minutes(1))) struct Listing {
    private static let commands = """
    availableCommands=[{"name": "review", "description": "Look\\nover  it", "input": {"hint": "what"}}, {"name": "/undo"}, {"name": "undo"}, 7, {"name": "a b"}, {"name": ""}]
    """
    private static let expected = [Command(name: "review", description: "Look over it", hint: "what"), Command(name: "undo")]

    /// The session is made only to ask, so it's removed again.
    @Test(arguments: [true, false]) func leavesNothingBehind(early: Bool) async throws {
        let update = "update(\"available_commands_update\", \(Self.commands))"
        let agent = try FakeAgent(handshake("{\"sessionCapabilities\": {\"delete\": {}}}", """
        new = recv()
        if \(early ? "True" : "False"): \(update)
        reply(new, {"sessionId": "s1"})
        if \(early ? "False" : "True"): \(update); \(update)
        log.write(json.dumps({"method": "env " + os.environ["HARK_LIST_COMMANDS"]}) + "\\n")
        reply(recv(), {}); recv()
        """), handshake: false)
        defer { agent.delete() }
        let notes = Notes()
        #expect(await play(agent.session(nil, notes.add)) == [.finished])
        #expect(notes.list.first == .commands(Self.expected))
        #expect(try methods(agent) == ["initialize", "session/new", "env 1", "session/delete"])
        #expect(try await agent.isGone())
    }

    @Test func commandsAreNotedWhileWorking() async throws {
        let agent = try FakeAgent("update(\"available_commands_update\", \(Self.commands)); text(\"hi\"); stop()")
        defer { agent.delete() }
        let notes = Notes()
        #expect(await play(agent.session("hi", notes.add)) == [.text("hi"), .finished])
        #expect(notes.list == [.session("s1"), .commands(Self.expected), .session("s1"), .reply("hi", in: "s1")])
    }
}

@Test func sessionsLastAsLongAsTheTimeout() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/agents.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let p = Profile(name: "a", run: "x", protocol: .acp, sessionTimeout: 10)
    let start = Date(timeIntervalSince1970: 1_000_000)
    var memory = AgentMemory(url: url)
    #expect(memory.session(of: "a", p, now: start) == nil)
    memory.add(.session("s"), about: "a", p, now: start)
    #expect(memory.session(of: "a", p, now: start + 599) == "s")
    #expect(memory.session(of: "a", p, now: start + 600) == nil)
    #expect(memory.session(of: "b", p, now: start) == nil)
    // Every message starts the time over.
    memory.add(.session("s"), about: "a", p, now: start + 500)
    #expect(AgentMemory(url: url).session(of: "a", p, now: start + 1000) == "s", "also after Hark was restarted")

    var changed = p
    changed.name = "b"; changed.sessionTimeout = 60
    #expect(memory.session(of: "a", changed, now: start + 2000) == "s")
    changed.cwd = "/"
    #expect(memory.session(of: "a", changed, now: start + 500) == nil, "another folder is another conversation")
    memory.forgetSession(of: "a")
    #expect(memory.session(of: "a", p, now: start + 500) == nil)

    var always = p
    always.sessionTimeout = 0
    memory.add(.session("t"), about: "a", always, now: start)
    #expect(memory.session(of: "a", p, now: start) == nil)
}

@Test func pastSessionsCanBeGoneBackTo() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/agents.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let p = Profile(name: "a", run: "x", protocol: .acp, sessionTimeout: 10)
    let start = Date(timeIntervalSince1970: 1_000_000), later = start + 100_000
    var memory = AgentMemory(url: url)
    memory.add(.session("s"), about: "a", p, prompt: "first\n  thing", now: start)
    memory.add(.reply("done", in: "s"), about: "a", p, now: start)
    #expect(memory.past(of: "a", p, now: start) == [], "it's the one going on")
    memory.add(.session("s"), about: "a", p, prompt: "more", now: start + 1)
    memory.add(.session("t"), about: "a", p, prompt: "second", now: start + 2)
    #expect(memory.past(of: "a", p, now: start + 3) == [.init(id: "s", title: "first thing", date: start + 1)])
    #expect(memory.past(of: "a", p, now: later).map(\.id) == ["t", "s"])
    #expect(memory.past(of: "b", p, now: later) == [])

    #expect(memory.goBack(to: "x", of: "a", p, now: later) == nil)
    #expect(memory.goBack(to: "s", of: "a", p, now: later)?.reply == "done")
    #expect(memory.session(of: "a", p, now: later) == "s" && memory.isPicked("a", p))
    #expect(memory.past(of: "a", p, now: later).map(\.id) == ["t"])

    var restarted = AgentMemory(url: url)
    #expect(restarted.session(of: "a", p, now: later) == "s" && restarted.isPicked("a", p))
    #expect(try !String(contentsOf: url, encoding: .utf8).contains("done"), "replies aren't saved")
    restarted.add(.lost("s"), about: "a", p, now: later)
    #expect(restarted.session(of: "a", p, now: later) == nil && restarted.past(of: "a", p, now: later).count == 2)

    memory.add(.session("s"), about: "a", p, prompt: "again", now: later)
    #expect(!memory.isPicked("a", p))
    for i in 0..<60 { memory.add(.session("n\(i)"), about: "a", p, prompt: "p", now: later) }
    #expect(memory.past(of: "a", p, now: later + 10_000).count == AgentMemory.maxPast)

    var never = p
    never.sessionTimeout = 0
    #expect(memory.past(of: "a", never, now: later) == [])
    memory.forgetPast()
    #expect(AgentMemory(url: url).past(of: "a", p, now: later + 10_000) == [])
    #expect(memory.session(of: "a", p, now: later) == "n59", "the conversation itself goes on")
}

@Test func agentsNameTheirConversations() async throws {
    let agent = try FakeAgent("""
    update("session_info_update", updatedAt="2026-01-01T00:00:00Z")
    update("session_info_update", title="Fix\\n the login")
    update("session_info_update", title=None)
    send(method="session/update", params={"sessionId": "child", "update": {"sessionUpdate": "session_info_update", "title": "Subagent"}})
    text("ok"); stop()
    """)
    defer { agent.delete() }
    let notes = Notes()
    #expect(await play(agent.session("hi", notes.add)) == [.text("ok"), .finished])
    #expect(notes.list == [.session("s1"), .title("Fix\n the login", of: "s1"), .title(nil, of: "s1"), .session("s1"), .reply("ok", in: "s1")])

    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/agents.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let p = Profile(name: "a", run: "x", protocol: .acp, sessionTimeout: 10)
    var memory = AgentMemory(url: url)
    for note in notes.list { memory.add(note, about: "a", p, prompt: "please fix it") }
    #expect(memory.past("s1", of: "a", p)?.title == "Fix the login", "it outlives the turn, and being cleared")
}

@Test func aTitleGivenLaterIsAskedForWithTheNextPrompt() async throws {
    let agent = try FakeAgent("""
    reply(recv(), {"protocolVersion": 1, "agentCapabilities": {"sessionCapabilities": {"resume": {}, "list": {}}}})
    reply(recv(), {}); prompt = recv(); asked = recv()
    reply(asked, {"sessions": [{"sessionId": "other", "cwd": "/", "title": "Other"}, {"sessionId": "s1", "cwd": "/", "title": "Login"}]})
    text("ok"); stop()
    """, handshake: false)
    defer { agent.delete() }
    let notes = Notes()
    #expect(await play(agent.session(resuming: "s1", notes.add)) == [.text("ok"), .finished])
    #expect(try methods(agent) == ["initialize", "session/resume", "session/prompt", "session/list"])
    #expect(notes.list == [.session("s1"), .title("Login", of: "s1"), .session("s1"), .reply("ok", in: "s1")])
}

@Test func conversationsSideBySideAreLeftOutOfThePastOnes() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/agents.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let p = Profile(name: "a", run: "x", protocol: .acp, sessionTimeout: 10)
    let start = Date(timeIntervalSince1970: 1_000_000)
    var memory = AgentMemory(url: url)
    for (i, id) in ["s", "t", "u"].enumerated() { memory.add(.session(id), about: "a", p, prompt: id, now: start + Double(i)) }
    #expect(memory.past(of: "a", p, except: ["s", "u"], now: start + 3).map(\.id) == ["t"])
    #expect(memory.past(of: "a", p, except: [], now: start + 3).map(\.id) == ["u", "t", "s"], "even the last one, if it was closed")
    #expect(memory.goBack(to: "s", of: "a", p, except: ["s"], now: start + 3) == nil)
    memory.forgetSession(of: "a", "s")
    #expect(memory.current(of: "a", p, now: start + 3)?.id == "u", "that was another one")
    #expect(memory.past("t", of: "a", p)?.title == "t")
    #expect(AgentMemory.goesOn(since: start, p, now: start + 599) && !AgentMemory.goesOn(since: start, p, now: start + 600))
}

@Test func theLastConversationIsKnownEvenWhenItIsOver() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/agents.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let p = Profile(name: "a", run: "x", protocol: .acp, sessionTimeout: 10)
    let start = Date(timeIntervalSince1970: 1_000_000), later = start + 100_000
    var memory = AgentMemory(url: url)
    #expect(memory.last(of: "a", p, now: start) == nil)
    memory.add(.session("s"), about: "a", p, prompt: "first", now: start)
    memory.add(.session("t"), about: "a", p, prompt: "second", now: start + 1)
    let t = AgentMemory.Past(id: "t", title: "second", date: start + 1)
    #expect(memory.last(of: "a", p, now: start + 2)?.past == t && memory.last(of: "a", p, now: start + 2)?.goesOn == true)
    #expect(memory.last(of: "a", p, now: later)?.past == t && memory.last(of: "a", p, now: later)?.goesOn == false, "too long ago to go on")

    // The one picked, not the newest.
    _ = memory.goBack(to: "s", of: "a", p, now: later)
    #expect(memory.last(of: "a", p, now: later)?.past == AgentMemory.Past(id: "s", title: "first", date: start) && memory.last(of: "a", p, now: later)?.goesOn == true)
    memory.forgetPast()
    #expect(memory.last(of: "a", p, now: later)?.past == AgentMemory.Past(id: "s", title: "", date: later) && memory.last(of: "a", p, now: later)?.goesOn == true)
    memory.forgetSession(of: "a")
    #expect(memory.last(of: "a", p, now: later) == nil)
}

@Test func commandsAreKeptForADay() {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/agents.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    var p = Profile(name: "a", run: "x", protocol: .acp)
    var memory = AgentMemory(url: url)
    #expect(memory.commands(of: "a", p) == nil && memory.needsCommands(of: "a", p))
    memory.add(.commands([Command(name: "c")]), about: "a", p)
    #expect(AgentMemory(url: url).commands(of: "a", p) == [Command(name: "c")])
    #expect(!memory.needsCommands(of: "a", p) && memory.needsCommands(of: "a", p, now: .now + 90_000))
    p.run = "y"
    #expect(memory.commands(of: "a", p) == nil && memory.needsCommands(of: "a", p))
}
