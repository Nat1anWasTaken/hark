import AppKit
import RunCore
import Testing
@testable import BarUI

/// A bar that's open as far as it knows, with a run that's just begun.
private final class Steerer {
    let bar = BarController()
    let view: BarView
    var prompts: [String] = []
    var sent: [String] = []
    var draft: String { view.prompt.string }

    init(_ steps: [ScriptedSession.Step], takesSteers: Bool = true) throws {
        view = try #require((Mirror(reflecting: bar).descendant("panel") as? NSPanel)?.contentView as? BarView)
        bar.appears = false
        bar.onSubmit = { [unowned self] in
            prompts.append($0)
            return ScriptedSession(steps, takesSteers: takesSteers)
        }
        bar.onSent = { [unowned self] in sent.append($0) }
        bar.show()
        bar.type("go")
        bar.submit()
    }

    func wait(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    func say(_ text: String) {
        bar.type(text)
        bar.submit()
    }
}

private let forever = ScriptedSession.Step.wait(.seconds(60))

@Test func theBarStaysLockedForAgentsThatCannotBeSteered() async throws {
    let s = try Steerer([.emit(.text("a")), forever])
    await s.wait { s.view.transcript.hasReply }
    #expect(!s.view.prompt.isEditable && !s.view.mic.isEnabled && s.view.send.isRunning)
    #expect(s.draft == "go")
    s.bar.submit()
    s.bar.setListening(true)
    #expect(s.sent == ["go"] && !s.bar.isListening)
    s.bar.stop()
}

@Test func whatIsSaidMeanwhileGoesToTheSameRun() async throws {
    let s = try Steerer([.emit(.steerable), .emit(.text("a")), forever])
    await s.wait { s.view.transcript.hasReply }
    #expect(s.view.prompt.isEditable && s.view.mic.isEnabled && s.draft.isEmpty)
    #expect(s.view.send.isRunning, "nothing to send, so it stops")
    s.bar.type("no, b")
    #expect(!s.view.send.isRunning && s.view.send.isEnabled)
    s.view.send.onPress()
    #expect(s.bar.isRunning && s.draft.isEmpty && s.view.send.isRunning)
    #expect(s.sent == ["go", "no, b"] && s.prompts == ["go"])
    s.view.send.onPress()
    await s.wait { !s.bar.isRunning }
    #expect(s.bar.contents.hasPrefix("a"), "the user's own words aren't the reply")
}

@Test func steeringCanBeSpoken() async throws {
    let s = try Steerer([.emit(.steerable), forever])
    await s.wait { s.view.prompt.isEditable }
    s.bar.setListening(true)
    s.bar.setDictation(finalized: "only the tests", volatile: "")
    s.bar.submit()
    s.bar.dictationEnded()
    #expect(s.sent == ["go", "only the tests"] && s.prompts == ["go"])
    s.bar.stop()
}

@Test func commandsWaitForTheNextTurnButPathsDoNot() async throws {
    let s = try Steerer([.emit(.steerable), forever])
    await s.wait { s.view.prompt.isEditable }
    s.say("/new and more")
    #expect(s.sent == ["go"] && s.draft == "/new and more" && s.bar.contents.contains("指令"))
    s.say("/etc/hosts is the wrong one")
    #expect(s.sent.count == 2)
    s.bar.stop()
}

@Test func refusedWordsComeBackBeforeNewerOnes() async throws {
    let s = try Steerer([.emit(.steerable), forever], takesSteers: false)
    await s.wait { s.view.prompt.isEditable }
    s.say("one")
    s.bar.type("two")
    await s.wait { s.draft == "one\ntwo" }
    #expect(s.bar.isRunning && s.bar.contents.contains("refused"))

    // Not into the middle of what's being said.
    s.say("three")
    s.bar.setListening(true)
    s.bar.setDictation(finalized: "four", volatile: "")
    await s.wait { s.bar.contents.contains("refused") }
    #expect(s.draft == "four")
    s.bar.setListening(false)
    s.bar.dictationEnded()
    #expect(s.draft == "three\nfour")
    s.bar.stop()
}

@Test func stoppingBeforeAnyOutputGivesEverythingBack() async throws {
    let s = try Steerer([.emit(.steerable), forever])
    await s.wait { s.view.prompt.isEditable }
    s.say("and that")
    await s.wait { !s.view.transcript.isEmpty }
    s.bar.stop()
    #expect(!s.view.prompt.isEditable)
    await s.wait { !s.bar.isRunning }
    #expect(s.draft == "go\nand that" && s.view.transcript.isEmpty)
}

@Test func aDraftOutlivesTheRun() async throws {
    let s = try Steerer([.emit(.steerable), .wait(.milliseconds(60)), .emit(.text("a")), .emit(.finished)])
    await s.wait { s.view.prompt.isEditable }
    s.bar.type("next")
    await s.wait { !s.bar.isRunning }
    #expect(s.draft == "next" && s.view.prompt.selection.length == 0, "typing on mustn't replace it")
    s.bar.submit()
    #expect(s.prompts == ["go", "next"])
    s.bar.stop()
}

@Test func failingGivesThePromptBack() async throws {
    let s = try Steerer([.emit(.steerable), .wait(.milliseconds(20)), .emit(.failed("no"))])
    await s.wait { !s.bar.isRunning }
    #expect(s.draft == "go")
}

@Test func steersSplitTheReply() {
    let v = TranscriptView(frame: NSRect(x: 0, y: 0, width: 596, height: 400))
    v.add(.steered("first"))
    #expect(!v.hasReply && !v.isEmpty)
    v.add(.text("before"))
    v.add(.steered("mine"))
    v.add(.text("after"))
    #expect(v.lastReply == "after" && v.hasReply)
    v.flush()
    #expect(v.lastReply == "after" && v.plainText == "before\nafter")
}

@Test func textFadesInHoweverMuchFollowsIt() throws {
    let v = TranscriptView(frame: NSRect(x: 0, y: 0, width: 596, height: 400))
    v.add(.text("first"))
    for i in 0..<3 { v.add(.steered("\(i)")); v.add(.activity(Activity(id: "\(i)", title: "t", state: .done))) }
    v.flush()
    for _ in 0..<20 { _ = v.tick(0.1) }
    func find(in view: NSView) -> StreamingText? { view as? StreamingText ?? view.subviews.lazy.compactMap { find(in: $0) }.first }
    let text = try #require(find(in: v))
    let faded = text.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor
    #expect((faded?.alphaComponent ?? 1) > 0.5)
}
