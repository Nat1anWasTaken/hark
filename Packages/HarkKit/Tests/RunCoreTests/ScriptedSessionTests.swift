import RunCore
import Testing

@Test func playsStepsAndWaitsForAnswers() async {
    let ask = PermissionRequest(id: "p", title: "?", options: [.init(id: "yes", label: "Yes", kind: .allowOnce)])
    let s = ScriptedSession([.emit(.text("a")), .ask(ask), .emit(.text("b")), .emit(.finished)])
    var seen: [RunEvent] = []
    for await e in s.events {
        seen.append(e)
        if case .permission(let r) = e { await s.respond(to: r.id, with: "yes") }
    }
    #expect(seen == [.text("a"), .permission(ask), .text("b"), .finished])
}

@Test func cancelWithdrawsQuestions() async {
    let ask = PermissionRequest(id: "p", title: "?", options: [])
    let s = ScriptedSession([.ask(ask), .emit(.text("never")), .emit(.finished)])
    var seen: [RunEvent] = []
    for await e in s.events {
        seen.append(e)
        if case .permission = e { await s.cancel() }
    }
    #expect(seen == [.permission(ask), .permissionWithdrawn("p"), .finished])
}
