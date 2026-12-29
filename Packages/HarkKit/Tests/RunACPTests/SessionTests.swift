import Foundation
import Launch
import RunCore
import Testing
@testable import RunACP

private func activity(_ id: String, _ title: String, _ state: Activity.State) -> RunEvent {
    .activity(Activity(id: id, title: title, state: state))
}

private func failure(_ events: [RunEvent]) -> String? {
    if case .failed(let message)? = events.last { message } else { nil }
}

private func options(_ kinds: (String, PermissionOption.Kind)...) -> [PermissionOption] {
    kinds.map { PermissionOption(id: "o-\($0.0)", label: "Name \($0.0)", kind: $0.1) }
}

private let opening = [
    #"{"id":1,"jsonrpc":"2.0","method":"initialize","params":{"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false},"clientInfo":{"name":"hark","version":"0.1.0"},"protocolVersion":1}}"#,
    #"{"id":2,"jsonrpc":"2.0","method":"session/new","params":{"cwd":"/private/tmp","mcpServers":[]}}"#,
    #"{"id":3,"jsonrpc":"2.0","method":"session/prompt","params":{"prompt":[{"text":"hi","type":"text"}],"sessionId":"s1"}}"#,
]
private let cancelMessage = #"{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"s1"}}"#

private func answer(_ id: String, _ outcome: String) -> String {
    #"{"id":\#(id),"jsonrpc":"2.0","result":{"outcome":\#(outcome)}}"#
}
private let cancelledOutcome = #"{"outcome":"cancelled"}"#

@Suite(.timeLimit(.minutes(1))) struct Sessions {
    @Test func showsTextAndTools() async throws {
        let agent = try FakeAgent("""
        update("available_commands_update", availableCommands=[])
        update("agent_thought_chunk", content={"type": "text", "text": "hmm"}, messageId="t")
        text("Hel", "m1"); text("lo 👩‍👧", "m1")
        update("plan", entries=[])
        update("tool_call", toolCallId="c1", title="Read a.txt", kind="read", status="pending")
        update("tool_call_update", toolCallId="c1", status="in_progress")
        update("tool_call_update", toolCallId="c1", status="completed", content=[])
        update("tool_call", toolCallId="c2", title="ls", status="in_progress")
        update("tool_call_update", toolCallId="c2", status="failed")
        text("Done", "m2")
        stop()
        """)
        defer { agent.delete() }
        let events = await play(agent.session())
        #expect(events == [
            .text("Hel"), .text("lo 👩‍👧"),
            activity("c1", "Read a.txt", .running), activity("c1", "Read a.txt", .done),
            activity("c2", "ls", .running), activity("c2", "ls", .failed),
            .text("\n\nDone"), .finished,
        ])
        #expect(try agent.received == opening)
        #expect(try await agent.isGone())
    }

    @Test func promptArrivesIntact() async throws {
        let agent = try FakeAgent(#"text(prompt["params"]["prompt"][0]["text"]); stop()"#)
        defer { agent.delete() }
        let prompt = "it's \"quoted\" $(x) \\ 繁體 👩‍👩‍👧‍👦\n\ttab \u{2028} / end\n"
        #expect(await play(agent.session(prompt)) == [.text(prompt), .finished])
    }

    // MARK: Permission

    @Test func permissionIsAnsweredWithTheChoice() async throws {
        let agent = try FakeAgent("""
        update("tool_call", toolCallId="c1", title="rm -rf build")
        ask(0, {"toolCallId": "c1"}, "allow_once", "allow_always", "reject_once", "reject_always")
        recv()
        ask("a-1", {"toolCallId": "c2", "title": "curl x"}, "reject_once", "allow_once")
        text(recv()["result"]["outcome"]["optionId"])
        stop()
        """)
        defer { agent.delete() }
        let session = agent.session()
        let events = await play(session) {
            guard case .permission(let request) = $0 else { return }
            await session.respond(to: request.id, with: request.title == "curl x" ? "o-reject_once" : "o-allow_once")
        }
        #expect(events == [
            activity("c1", "rm -rf build", .running),
            .permission(PermissionRequest(id: "permission-1", title: "rm -rf build", options: options(
                ("allow_once", .allowOnce), ("allow_always", .allowAlways), ("reject_once", .rejectOnce), ("reject_always", .rejectAlways)))),
            .permission(PermissionRequest(id: "permission-2", title: "curl x", options: options(
                ("reject_once", .rejectOnce), ("allow_once", .allowOnce)))),
            .text("o-reject_once"), .finished,
        ])
        #expect(try agent.received == opening + [
            answer("0", #"{"optionId":"o-allow_once","outcome":"selected"}"#),
            answer("\"a-1\"", #"{"optionId":"o-reject_once","outcome":"selected"}"#),
        ])
    }

    /// 7 and "7" are different ids, and answers may come in any order.
    @Test func twoQuestionsAtOnce() async throws {
        let agent = try FakeAgent("""
        ask(7, {"toolCallId": "c1", "title": "one"}, "allow_once")
        ask("7", {"toolCallId": "c2", "title": "two"}, "reject_once")
        recv(); recv(); stop()
        """)
        defer { agent.delete() }
        let session = agent.session()
        var waiting: [PermissionRequest] = []
        let events = await play(session) {
            guard case .permission(let request) = $0 else { return }
            waiting.append(request)
            guard waiting.count == 2 else { return }
            for w in waiting.reversed() { await session.respond(to: w.id, with: w.options[0].id) }
            await session.respond(to: request.id, with: request.options[0].id)
        }
        #expect(events.last == .finished && events.count == 3)
        #expect(try agent.received == opening + [
            answer("\"7\"", #"{"optionId":"o-reject_once","outcome":"selected"}"#),
            answer("7", #"{"optionId":"o-allow_once","outcome":"selected"}"#),
        ])
    }

    // MARK: Cancelling

    @Test func cancelWithdrawsQuestions() async throws {
        let agent = try FakeAgent("""
        ask(1, {"toolCallId": "c1", "title": "one"}, "allow_once")
        ask("x", {"toolCallId": "c2", "title": "two"}, "allow_once")
        recv(); recv(); recv()
        ask(2, {"toolCallId": "c3", "title": "three"}, "allow_once")
        recv(); stop("cancelled")
        """)
        defer { agent.delete() }
        let session = agent.session()
        let events = await play(session) {
            if case .permission(let r) = $0, r.title == "two" { await session.cancel(); await session.cancel() }
        }
        #expect(events.dropFirst(2) == [.permissionWithdrawn("permission-1"), .permissionWithdrawn("permission-2"), .finished])
        #expect(try agent.received == opening + [
            cancelMessage, answer("1", cancelledOutcome), answer("\"x\"", cancelledOutcome), answer("2", cancelledOutcome),
        ])
        #expect(try await agent.isGone())
    }

    @Test(arguments: [#"stop("cancelled")"#, #"send(id=3, error={"code": -32603, "message": "aborted"})"#, "sys.exit(1)"])
    func cancelWhileStreaming(ending: String) async throws {
        let agent = try FakeAgent("""
        update("tool_call", toolCallId="c", title="t")
        text("one"); recv()
        text(" two"); update("tool_call_update", toolCallId="c", status="failed")
        \(ending)
        """)
        defer { agent.delete() }
        let session = agent.session()
        let events = await play(session) { if $0 == .text("one") { await session.cancel() } }
        #expect(events == [activity("c", "t", .running), .text("one"), .text(" two"), activity("c", "t", .failed), .finished])
        #expect(try agent.received == opening + [cancelMessage])
    }

    @Test func cancelBeforeAnythingRuns() async throws {
        let agent = try FakeAgent("")
        defer { agent.delete() }
        let session = agent.session()
        await session.cancel()
        #expect(await play(session) == [.finished])
    }

    /// The agent never gets to a session, so there's nothing to cancel there.
    @Test func cancelBeforeTheSessionExists() async throws {
        let agent = try FakeAgent("reply(recv(), {\"protocolVersion\": 1}); recv(); time.sleep(30)", handshake: false)
        defer { agent.delete() }
        let session = agent.session()
        while ((try? agent.received) ?? []).count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        let began = ContinuousClock.now
        await session.cancel()
        #expect(await play(session) == [.finished])
        #expect(ContinuousClock.now - began < .seconds(1))
        #expect(try agent.received == Array(opening.prefix(2)))
        #expect(try await agent.isGone())
    }

    /// Ignores both the message and the polite signal.
    @Test func cancelWhenTheAgentWontStop() async throws {
        let agent = try FakeAgent("""
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        text("go")
        while True: time.sleep(1)
        """)
        defer { agent.delete() }
        let session = agent.session()
        var began = ContinuousClock.now
        let events = await play(session) {
            guard $0 == .text("go") else { return }
            began = .now
            await session.cancel()
        }
        #expect(events == [.text("go"), .finished])
        #expect((.seconds(2.9) ... .seconds(4.5)).contains(ContinuousClock.now - began))
        #expect(try await agent.isGone())
    }

    @Test func abandonKillsAtOnce() async throws {
        let agent = try FakeAgent("""
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        text("go")
        while True: time.sleep(1)
        """)
        defer { agent.delete() }
        let session = agent.session()
        // From here, as starting the agent can take long on a busy machine.
        var began = ContinuousClock.now
        let events = await play(session) {
            guard $0 == .text("go") else { return }
            began = .now
            session.abandon()
        }
        #expect(failure(events) != nil)
        #expect(ContinuousClock.now - began < .seconds(8))
        #expect(try await agent.isGone())
    }

    // MARK: Trouble

    @Test func deathMidwayShowsStandardError() async throws {
        let agent = try FakeAgent("""
        text("partial")
        sys.stderr.write("starting\\n\\x1b[31mpanic:\\x1b[0m out of cheese\\n"); sys.exit(3)
        """)
        defer { agent.delete() }
        let events = await play(agent.session())
        #expect(events == [.text("partial"), .failed("Agent 還沒完成就結束了，結束代碼 3。\nstarting\npanic: out of cheese")])
    }

    @Test func missingCommandIsExplained() async {
        let events = await play(ACPSession(Profile(name: "t", cwd: "/", run: "no_such_agent_x", protocol: .acp), prompt: "hi"))
        #expect(failure(events)?.contains("no_such_agent_x: command not found") == true)
        #expect(failure(events)?.contains(".command") == false)
        let nowhere = await play(ACPSession(Profile(name: "t", cwd: "/no/such", run: "true", protocol: .acp), prompt: "hi"))
        #expect(nowhere == [.failed("找不到工作目錄「/no/such」。")])
    }

    @Test func noiseAndUnknownMessagesDoNotMatter() async throws {
        let agent = try FakeAgent("""
        raw("Loading...\\n\\n{}\\n[]\\n{broken\\n")
        sys.stdout.buffer.write(b"\\xff\\xfe\\n"); sys.stdout.flush()
        send(id=99, result={})
        send(method="_vendor/thing", params={"a": 1}); send(method="$/progress")
        send(id="r", method="fs/read_text_file", params={"sessionId": "s1", "path": "/etc/passwd"}); recv()
        send(id=4, method="terminal/create"); recv()
        text("ok"); stop()
        """)
        defer { agent.delete() }
        #expect(await play(agent.session()) == [.text("ok"), .finished])
        #expect(try agent.received == opening + ["\"r\"", "4"].map {
            #"{"error":{"code":-32601,"message":"Method not found"},"id":\#($0),"jsonrpc":"2.0"}"#
        })
    }

    @Test(arguments: [
        (#"reply(recv(), {"protocolVersion": 2}); recv()"#, "這個 agent 使用 ACP 第 2 版，Hark 只支援第 1 版。"),
        (#"reply(recv(), {"protocolVersion": "1.0"}); recv()"#, Failure.unreadable),
        (#"reply(recv(), {"protocolVersion": 1}); send(id=recv()["id"], error={"code": -32000, "message": "Authentication required"}); recv()"#,
         "請先在終端機登入這個 agent，再試一次。"),
        (#"handshake(); send(id=3, error={"code": -32603, "message": "Model is overloaded"}); recv()"#, "Model is overloaded"),
    ])
    func refusalsAreExplained(script: String, message: String) async throws {
        let agent = try FakeAgent(script, handshake: false)
        defer { agent.delete() }
        #expect(await play(agent.session()) == [.failed(message)])
        #expect(try await agent.isGone())
    }

    @Test(arguments: [
        ("end_turn", nil), ("cancelled", nil), ("max_tokens", "token 上限"), ("max_turn_requests", "步驟上限"),
        ("refusal", "拒絕"), ("new_reason", "new_reason"),
    ] as [(String, String?)])
    func stopReasons(reason: String, message: String?) async throws {
        let agent = try FakeAgent("text('kept'); stop('\(reason)')")
        defer { agent.delete() }
        let events = await play(agent.session())
        #expect(events.count == 2 && events[0] == .text("kept"))
        if let message { #expect(failure(events)?.contains(message) == true) } else { #expect(events[1] == .finished) }
    }

    // MARK: Transport

    @Test func splitAndMergedLines() async throws {
        let agent = try FakeAgent("""
        def chunk(t): return json.dumps({"method": "session/update", "params": {"sessionId": "s1", "update": {
            "sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": t}}}}, ensure_ascii=False).encode() + b"\\n"
        for b in chunk("繁👩‍👧"): os.write(1, bytes([b])); time.sleep(0.0005)
        end = line(id=3, result={"stopReason": "end_turn"}).strip().encode()
        # No line break after the last one, and then it's gone.
        os.write(1, chunk("a") + chunk("b") + b"\\r\\n" + chunk("c") + end)
        """)
        defer { agent.delete() }
        #expect(await play(agent.session()) == [.text("繁👩‍👧"), .text("a"), .text("b"), .text("c"), .finished])
    }

    @Test func megabytesInOneLine() async throws {
        let agent = try FakeAgent("""
        update("tool_call", toolCallId="c", title="cat big")
        update("tool_call_update", toolCallId="c", status="completed", rawOutput="y" * (8 << 20))
        text("z" * (3 << 20)); text("more"); stop()
        """)
        defer { agent.delete() }
        let events = await play(agent.session())
        #expect(events.dropFirst(2).count == 2 && events.last == .finished)
        #expect(text(events).utf8.count < Conversation.limit + 100)
        #expect(text(events).hasSuffix("沒有顯示。）"))
    }

    @Test func nothingItStartedIsLeftBehind() async throws {
        let agent = try FakeAgent("""
        subprocess.Popen(["/bin/sleep", "60"])
        subprocess.Popen([sys.executable, "-c", "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); print('{}', flush=True); time.sleep(60)"])
        time.sleep(0.5); text("ok"); stop()
        """)
        defer { agent.delete() }
        #expect(await play(agent.session()) == [.text("ok"), .finished])
        #expect(try await agent.isGone())
    }
}
