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
        #expect(notes.list == [.session("s1"), .session("s1")], "once it's sent and once it's answered")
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
        #expect(notes.list == [.session("s1"), .commands(Self.expected), .session("s1")])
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
    always.sessionTimeout = nil
    memory.add(.session("t"), about: "a", always, now: start)
    #expect(memory.session(of: "a", p, now: start) == nil)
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
