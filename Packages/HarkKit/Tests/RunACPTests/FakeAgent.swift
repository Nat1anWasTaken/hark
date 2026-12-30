import Foundation
import Launch
import RunCore
import Testing
@testable import RunACP

/// A small ACP agent in Python. Each test writes what its agent does; the
/// helpers below keep that short. Everything it's sent ends up in a log.
struct FakeAgent {
    private static let helpers = """
    import json, os, signal, subprocess, sys, time
    here = sys.argv[1]
    open(here + "/group", "w").write(str(os.getpgrp()))
    log = open(here + "/log", "w")

    def recv():
        line = sys.stdin.readline()
        if not line: sys.exit(0)
        log.write(line); log.flush()
        return json.loads(line)

    def raw(s): sys.stdout.write(s); sys.stdout.flush()
    def line(**m): return json.dumps({"jsonrpc": "2.0", **m}) + "\\n"
    def send(**m): raw(line(**m))
    def reply(m, result): send(id=m["id"], result=result)
    def stop(reason="end_turn"): reply(prompt, {"stopReason": reason}); recv()
    def update(type, **u): send(method="session/update", params={"sessionId": "s1", "update": {"sessionUpdate": type, **u}})
    def text(t, id=None): update("agent_message_chunk", content={"type": "text", "text": t}, **({"messageId": id} if id else {}))
    def ask(id, call, *kinds):
        options = [{"optionId": "o-" + k, "name": "Name " + k, "kind": k} for k in kinds]
        send(id=id, method="session/request_permission", params={"sessionId": "s1", "toolCall": call, "options": options})
    def handshake():
        reply(recv(), {"protocolVersion": 1, "agentCapabilities": {}, "authMethods": []})
        reply(recv(), {"sessionId": "s1"})
        return recv()


    """

    let folder = FileManager.default.temporaryDirectory.appending(path: "hark-acp-\(UUID().uuidString)", directoryHint: .isDirectory)

    init(_ script: String, handshake: Bool = true) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = Self.helpers + (handshake ? "prompt = handshake()\n" : "") + script + "\n"
        try Data(source.utf8).write(to: folder.appending(path: "agent.py"))
    }

    func session(_ prompt: String? = "hi", resuming earlier: String? = nil, insisting: Bool = false, _ onNote: @escaping @Sendable (AgentNote) -> Void = { _ in }) -> ACPSession {
        let run = "/usr/bin/python3 -I '\(folder.path)/agent.py' '\(folder.path)'"
        return ACPSession(Profile(name: "fake", cwd: "/private/tmp", run: run, protocol: .acp), prompt: prompt, resuming: earlier, insisting: insisting, onNote: onNote)
    }

    /// Every line the agent was sent, with sorted keys.
    var received: [String] {
        get throws {
            try String(contentsOf: folder.appending(path: "log"), encoding: .utf8).split(separator: "\n").map { try canonical(String($0)) }
        }
    }

    /// Whether its whole process group went away, given a moment.
    func isGone() async throws -> Bool {
        let group = try #require(pid_t(String(contentsOf: folder.appending(path: "group"), encoding: .utf8)))
        for _ in 0..<60 {
            if kill(-group, 0) != 0, errno == ESRCH { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    func delete() { try? FileManager.default.removeItem(at: folder) }
}

func canonical(_ json: String) throws -> String {
    let value = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
}

/// All events, reacting to them as they come.
func play(_ session: ACPSession, _ react: (RunEvent) async -> Void = { _ in }) async -> [RunEvent] {
    var seen: [RunEvent] = []
    for await event in session.events {
        seen.append(event)
        await react(event)
    }
    return seen
}

func text(_ events: [RunEvent]) -> String {
    events.reduce(into: "") { if case .text(let t) = $1 { $0 += t } }
}
