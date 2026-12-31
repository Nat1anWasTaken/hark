import AppKit
import QuartzCore
import RunCore
import Testing
@testable import BarUI

// The bar is never shown here: all of this has to work while hidden too.

private final class Harness {
    let bar = BarController()
    var prompts: [String] = []
    var listening: [Bool] = []
    var hidden: [String] = []
    var session: ScriptedSession?

    init(_ steps: [ScriptedSession.Step] = []) {
        bar.onSubmit = { [unowned self] in
            prompts.append($0)
            session = ScriptedSession(steps)
            return session!
        }
        bar.onListen = { [unowned self] in listening.append($0) }
        bar.onHiddenEvent = { [unowned self] event, _ in
            switch event {
            case .finished(_, let reply): hidden.append("finished \(reply)")
            case .failed(_, let message): hidden.append("failed \(message)")
            case .permission(_, let title): hidden.append("permission \(title)")
            }
        }
    }

    func wait(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }
}

@Test func sendsOnceAndReportsWhenHidden() async {
    let h = Harness([.wait(.milliseconds(30)), .emit(.text("hi")), .emit(.finished)])
    h.bar.type("  hello ")
    h.bar.submit()
    h.bar.submit()
    #expect(h.prompts == ["hello"])
    await h.wait { !h.bar.isRunning }
    #expect(h.hidden == ["finished hi"])
}

@Test func blankPromptsAreNotSent() {
    let h = Harness()
    h.bar.type(" \n ")
    h.bar.submit()
    #expect(h.prompts.isEmpty && !h.bar.isRunning)
}

@Test func failingKeepsThePrompt() async {
    let h = Harness([.emit(.failed("no"))])
    h.bar.type("again")
    h.bar.submit()
    await h.wait { !h.bar.isRunning }
    #expect(h.hidden == ["failed no"])
    h.bar.submit()
    #expect(h.prompts == ["again", "again"])
}

@Test func enterWhileTalkingWaitsForTheLastWords() async {
    let h = Harness([.emit(.finished)])
    h.bar.setListening(true)
    h.bar.setDictation(finalized: "", volatile: "run the")
    h.bar.submit()
    #expect(h.listening == [true, false] && h.prompts.isEmpty)
    h.bar.setDictation(finalized: "Run the tests.", volatile: "")
    h.bar.dictationEnded()
    #expect(h.prompts == ["Run the tests."])
}

@Test func failedDictationIsNotSent() {
    let h = Harness()
    h.bar.type("keep this")
    h.bar.setListening(true)
    h.bar.submit()
    h.bar.dictationEnded("no network")
    #expect(h.prompts.isEmpty && h.bar.contents.contains("no network"))
    h.bar.submit()
    #expect(h.prompts == ["keep this"])
}

@Test func dictationGoesAfterWhatIsThere() {
    let h = Harness()
    h.bar.type("Fix")
    h.bar.setListening(true)
    h.bar.setDictation(finalized: "the tests", volatile: "")
    h.bar.setListening(false)
    h.bar.dictationEnded()
    h.bar.submit()
    #expect(h.prompts == ["Fix the tests"])
    // Late results of a session that's over change nothing.
    h.bar.setDictation(finalized: "x", volatile: "")
    #expect(h.prompts.count == 1)
}

@Test func questionsAreAskedOneByOne() async {
    func ask(_ id: String) -> PermissionRequest {
        .init(id: id, title: id, options: [.init(id: "no", label: "No", kind: .rejectOnce), .init(id: "yes", label: "Yes", kind: .allowOnce)])
    }
    let h = Harness([.emit(.permission(ask("p1"))), .ask(ask("p2")), .emit(.text("ok")), .emit(.finished)])
    h.bar.readingTime = 0
    h.bar.type("go")
    h.bar.submit()
    await h.wait { h.hidden.count == 2 }
    #expect(h.bar.question?.id == "p1")
    h.bar.allow()
    #expect(h.bar.question?.id == "p2")
    h.bar.allow()
    #expect(h.bar.question == nil)
    await h.wait { !h.bar.isRunning }
    #expect(await h.session?.answers == ["p2": "yes"])
}

@Test func nothingIsAllowedWithoutAOnceOption() {
    let v = PermissionView(frame: .zero)
    v.show(.init(id: "p", title: "?", options: [.init(id: "a", label: "Always", kind: .allowAlways), .init(id: "n", label: "No", kind: .rejectOnce)]))
    #expect(v.primary == nil)
}

@Test func stoppingEndsTheRun() async {
    let h = Harness([.emit(.text("a")), .wait(.seconds(60)), .emit(.text("never"))])
    h.bar.type("go")
    h.bar.submit()
    try? await Task.sleep(for: .milliseconds(20))
    h.bar.stop()
    await h.wait { !h.bar.isRunning }
    #expect(h.hidden == ["finished a"])
}

@Test func talkingAgainWhileSettlingGoesOn() {
    let h = Harness()
    h.bar.setListening(true)
    h.bar.setDictation(finalized: "First", volatile: " part")
    h.bar.setListening(false)
    h.bar.setListening(true)
    #expect(h.listening == [true, false, true] && h.bar.isListening)
    h.bar.setDictation(finalized: "second.", volatile: "")
    h.bar.setListening(false)
    h.bar.dictationEnded()
    h.bar.submit()
    #expect(h.prompts == ["First part second."])
}

@Test func onlyASlowConnectionShows() async {
    let mic = MicButton(frame: .zero)
    mic.isListening = true
    mic.isConnecting = true
    #expect(!mic.isWaiting)
    mic.isConnecting = false
    try? await Task.sleep(for: .seconds(Motion.patience * 1.5))
    #expect(!mic.isWaiting)

    mic.isConnecting = true
    for _ in 0..<400 where !mic.isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(mic.isWaiting)
    mic.isConnecting = false
    #expect(!mic.isWaiting)
}

// MARK: Nothing approved by accident

private func question(_ id: String) -> PermissionRequest {
    .init(id: id, title: id, options: [.init(id: "yes", label: "Yes", kind: .allowOnce)])
}

@Test func answersMeantForSomethingElseDoNotCount() async {
    let h = Harness([.emit(.permission(question("p1"))), .emit(.permission(question("p2"))), .wait(.seconds(60))])
    // Long enough for a busy machine to get to the first answer in time.
    h.bar.readingTime = 1
    h.bar.type("go")
    h.bar.submit()
    await h.wait { h.hidden.count == 2 }
    h.bar.allow()
    #expect(h.bar.question?.id == "p1", "it has only just appeared")
    try? await Task.sleep(for: .milliseconds(1050))
    for _ in 0..<4 { h.bar.allow() }
    #expect(h.bar.question?.id == "p2", "a double click answers one of them")
    h.bar.stop()
}

@Test func errorsDoNotCoverQuestions() async {
    let h = Harness([.emit(.permission(question("p1"))), .wait(.seconds(60))])
    h.bar.type("go")
    h.bar.submit()
    await h.wait { h.bar.question != nil }
    h.bar.showError("late upload failed")
    h.bar.showStatus("reconnecting")
    #expect(!h.bar.contents.contains("late"))
    h.bar.stop()
}

// MARK: Text that's still wanted

@Test func stoppingBeforeAnyOutputGivesThePromptBack() async {
    let h = Harness([.wait(.seconds(60))])
    h.bar.type("long prompt")
    h.bar.submit()
    try? await Task.sleep(for: .milliseconds(20))
    h.bar.stop()
    await h.wait { !h.bar.isRunning }
    h.bar.submit()
    #expect(h.prompts == ["long prompt", "long prompt"])
    h.bar.stop()
}

@Test func whatIsTypedAfterAReplySurvives() async {
    let h = Harness([.emit(.text("hi")), .emit(.finished)])
    h.bar.type("first")
    h.bar.submit()
    await h.wait { !h.bar.isRunning }
    h.bar.type("second")
    h.bar.setListening(true)
    h.bar.setDictation(finalized: "half", volatile: "")
    h.bar.setListening(false)
    h.bar.dictationEnded()
    h.bar.submit()
    #expect(h.prompts == ["first", "second half"])
}

@Test func aSpokenPromptReplacesAnAnsweredOne() async {
    let h = Harness([.emit(.text("hi")), .emit(.finished)])
    h.bar.type("first")
    h.bar.submit()
    await h.wait { !h.bar.isRunning }
    h.bar.setListening(true)
    h.bar.setDictation(finalized: "next", volatile: "")
    h.bar.setListening(false)
    h.bar.dictationEnded()
    h.bar.submit()
    #expect(h.prompts == ["first", "next"])
}

// MARK: Going on with a conversation

/// Speaking gets the bar ready for a new prompt just as opening it does.
private func reopen(_ h: Harness) {
    h.bar.setListening(true)
    h.bar.setListening(false)
    h.bar.dictationEnded()
}

@Test func theReplyStaysWhileTheConversationGoesOn() async {
    let h = Harness([.emit(.text("hi")), .emit(.finished)])
    var goesOn = true
    h.bar.goesOn = { _ in goesOn }
    h.bar.type("first")
    h.bar.submit()
    await h.wait { !h.bar.isRunning }
    reopen(h)
    #expect(h.bar.contents.contains("hi"))
    h.bar.submit()
    #expect(h.prompts == ["first"], "the answered prompt is gone")
    goesOn = false
    reopen(h)
    #expect(!h.bar.contents.contains("hi"))
    goesOn = true
    reopen(h)
    #expect(!h.bar.contents.contains("hi"), "that was another conversation")
}

@Test func eachOwnerHasAConversation() async {
    let h = Harness([.emit(.text("from a")), .emit(.finished)])
    h.bar.appears = false
    h.bar.goesOn = { _ in true }
    h.bar.open("a")
    h.bar.type("first")
    h.bar.submit()
    await h.wait { !h.bar.isRunning }
    h.bar.hide()
    h.bar.open("b")
    #expect(!h.bar.contents.contains("from a") && h.bar.owner == "b")
    h.bar.hide()
    h.bar.open("a")
    #expect(h.bar.contents.contains("from a") && h.bar.owner == "a")
    #expect(h.bar.names == ["first"], "nothing was asked of b")
}

@Test func aProfileBeingTriedOutLeavesNoReply() async {
    let h = Harness()
    h.bar.goesOn = { _ in true }
    h.bar.run("try") { _ in ScriptedSession([.emit(.text("hi")), .emit(.finished)]) }
    await h.wait { !h.bar.isRunning }
    reopen(h)
    #expect(!h.bar.contents.contains("hi"))
}

// MARK: Lots of output

@Test func muchOutputIsSpreadOverFrames() {
    let v = TranscriptView(frame: NSRect(x: 0, y: 0, width: 596, height: 400))
    v.add(.text(String(repeating: "x\n", count: 20_000)))
    var frames = 0
    var longest = 0.0
    while !v.isDrained, frames < 5000 {
        let t = CACurrentMediaTime()
        v.flush()
        longest = max(longest, CACurrentMediaTime() - t)
        frames += 1
    }
    #expect(v.isDrained && frames > 3)
    #expect(v.plainText.count == 39_999)
    for i in 0..<100_000 { v.add(.rewriteLine("\(i)")) }
    v.drain()
    #expect(v.isDrained && v.plainText.hasSuffix("99999"))
    #expect(longest < 0.25, "\(longest)")
}

// MARK: The ball

/// A bar that's open as far as it knows, with nothing on the screen.
private func opened(_ steps: [ScriptedSession.Step]) -> Harness {
    let h = Harness(steps)
    h.bar.appears = false
    h.bar.readingTime = 0
    h.bar.show()
    h.bar.type("go")
    return h
}

@Test func closingLeavesABallOnlyWhileWorking() async {
    let h = opened([.wait(.seconds(60))])
    h.bar.hide()
    #expect(!h.bar.isBall && !h.bar.isShown)
    h.bar.show()
    h.bar.submit()
    h.bar.hide()
    #expect(h.bar.isBall && !h.bar.isShown)
    h.bar.hide()
    #expect(h.bar.isBall)
    h.bar.show()
    #expect(!h.bar.isBall && h.bar.isShown)
    h.bar.stop()
    h.bar.hide()
    #expect(!h.bar.isBall, "it was told to stop")
}

@Test func thePlaceholderIsAskedForAtEveryOpening() async {
    let h = opened([.wait(.milliseconds(30)), .emit(.text("hi")), .emit(.finished)])
    var asked = 0
    h.bar.onWantPlaceholder = { asked += 1 }
    h.bar.hide()
    #expect(asked == 0)
    h.bar.show()
    #expect(asked == 1)
    h.bar.submit()
    h.bar.hide()
    h.bar.show()
    #expect(asked == 2, "out of the ball")
    await h.wait { !h.bar.isRunning }
    #expect(asked == 3, "the next prompt may go on with this one")
    h.bar.submit()
    h.bar.hide()
    await h.wait { !h.bar.isRunning }
    #expect(asked == 3, "nobody sees it")
}

@Test func theBallSaysTheLastReplyButStaysClosed() async {
    let step = Activity(id: "1", title: "look", state: .done)
    let h = opened([.wait(.milliseconds(30)), .emit(.text("Let me look.")), .emit(.activity(step)), .emit(.text("## All **good**\n\n```\nok\n```")), .emit(.finished)])
    h.bar.submit()
    h.bar.hide()
    await h.wait { !h.bar.isRunning }
    #expect(h.bar.isBall && !h.bar.isShown)
    #expect(h.bar.ballText == "All good\nok")
    #expect(h.hidden.isEmpty, "it's on the screen already")
    h.bar.show()
    #expect(h.bar.isShown && !h.bar.isBall && h.bar.contents.contains("Let me look."))
    h.bar.hide()
    #expect(!h.bar.isShown && !h.bar.isBall)
}

@Test func theBallSaysWhatTheAgentIsDoing() async {
    let h = opened([
        .emit(.activity(.init(id: "1", title: "Read a.swift\nand more", state: .running))),
        .wait(.milliseconds(300)), .emit(.text("Now **this**")), .wait(.seconds(60)),
    ])
    h.bar.submit()
    h.bar.hide()
    await h.wait { h.bar.ballText == "Read a.swift" }
    await h.wait { h.bar.ballText == "Now this" }
    h.bar.show()
    h.bar.hide()
    #expect(h.bar.ballText == "Now this", "there at once")
    h.bar.stop()
}

@Test func theLatestWorkIsOneLine() {
    var w = LatestWork()
    func step(_ id: String, _ title: String, _ state: Activity.State = .running) -> RunEvent { .activity(.init(id: id, title: title, state: state)) }
    #expect(w.text.isEmpty)
    w.add(step("1", "one"))
    w.add(step("2", "two"))
    w.add(step("1", "one", .done))
    #expect(w.text == "two", "an earlier step isn't news")
    w.add(step("2", "ls **/*.swift **/*.md"))
    #expect(w.text == "ls **/*.swift **/*.md" && w.isStep, "not markup")
    w.add(step("2", "two, in full"))
    w.add(.text("\n"))
    #expect(w.text == "two, in full", "nothing written yet")
    w.add(.text("- **first**\n"))
    w.add(step("2", "two, in full", .done))
    #expect(w.text == "• first" && !w.isStep)
    w.add(.text("```\n"))
    #expect(w.text == "• first", "a fence says nothing")
    w.add(.text("10%"))
    w.add(.rewriteLine("20%"))
    #expect(w.text == "20%")
    w.add(.text(String(repeating: "x", count: 100_000) + "end"))
    #expect(w.text.hasSuffix("end") && w.text.count <= 500)
}

@Test func theBallSaysErrorsAndQuestions() async {
    let failing = opened([.wait(.milliseconds(20)), .emit(.failed("no"))])
    failing.bar.submit()
    failing.bar.hide()
    await failing.wait { !failing.bar.isRunning }
    #expect(failing.bar.isBall && failing.bar.ballText == "no")

    let asking = opened([.wait(.milliseconds(20)), .emit(.permission(question("p"))), .wait(.seconds(60))])
    asking.bar.submit()
    asking.bar.hide()
    await asking.wait { asking.bar.question != nil }
    #expect(asking.bar.isBall && asking.bar.ballText == "p")
    asking.bar.show()
    asking.bar.allow()
    asking.bar.hide()
    #expect(asking.bar.isBall && asking.bar.ballText.isEmpty, "back to work")
    asking.bar.stop()
}

@Test func theBallGoesAwayWhenThereIsNothingToSay() async {
    let h = opened([.wait(.milliseconds(20)), .emit(.finished)])
    h.bar.submit()
    h.bar.hide()
    await h.wait { !h.bar.isRunning }
    #expect(!h.bar.isBall && !h.bar.isShown)
}

/// On the screen, as only then does anything move, but without the keyboard.
@MainActor private func onScreen() throws -> (bar: BarController, panel: NSPanel, view: BarView) {
    let bar = BarController()
    bar.takesFocus = false
    let panel = try #require(Mirror(reflecting: bar).descendant("panel") as? NSPanel)
    return (bar, panel, try #require(panel.contentView as? BarView))
}

@MainActor private func eventually(_ done: () -> Bool) async {
    for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(done())
}

@Test func theBarExpandsAndClosesUpAgain() async throws {
    guard !Motion.reduced else { return }
    let (bar, panel, view) = try onScreen()
    bar.show()
    #expect(view.surface.width == BarView.dot && view.ball.isHidden, "out of nothing, not out of a ball")
    #expect(panel.alphaValue == 1, "seen from the first frame")
    await eventually { view.surface.width == BarView.width }
    bar.hide()
    await eventually { view.surface.width < BarView.width / 4 }
    #expect(view.ball.isHidden && panel.isVisible && panel.alphaValue == 1, "seen closing up, not only fading")
    await eventually { !panel.isVisible }
    #expect(view.surface.width == BarView.width, "ready for the next time")
}

@Test func reopeningTurnsRoundWhereItIs() async throws {
    guard !Motion.reduced else { return }
    let (bar, panel, view) = try onScreen()
    bar.show()
    await eventually { view.surface.width == BarView.width }
    bar.hide()
    await eventually { view.surface.width < BarView.width - 50 }
    let width = view.surface.width
    bar.show()
    #expect(view.surface.width == width)
    await eventually { view.surface.width == BarView.width }
    try? await Task.sleep(for: .milliseconds(300))
    #expect(panel.isVisible && panel.alphaValue == 1, "the fade it took over from is forgotten")
    bar.hide()
    await eventually { !panel.isVisible }
}

@Test func aKeyGoingDownShowsADotThatTheBarComesOutOf() async throws {
    guard !Motion.reduced else { return }
    let (bar, panel, view) = try onScreen()
    bar.expect(true)
    #expect(panel.isVisible && !panel.canBecomeKey && !bar.isShown)
    await eventually { view.surface.width == BarView.dot }
    #expect(view.surface.height == BarView.dot && view.ball.isHidden)
    #expect(view.hitTest(NSPoint(x: view.surface.midX, y: view.surface.midY)) == nil)
    bar.show()
    bar.expect(false)
    #expect(bar.isShown && panel.canBecomeKey && view.surface.width == BarView.dot, "from there on")
    await eventually { view.surface.width == BarView.width }
    bar.expect(true)
    #expect(view.surface.width == BarView.width, "open already")
    bar.hide()
    await eventually { !panel.isVisible }
}

@Test func theDotGoesAwayIfItWasAnotherKey() async throws {
    guard !Motion.reduced else { return }
    let (bar, panel, view) = try onScreen()
    bar.expect(true)
    await eventually { view.surface.width == BarView.dot }
    bar.expect(false)
    await eventually { view.surface.width < BarView.dot / 2 }
    bar.expect(true)
    await eventually { view.surface.width == BarView.dot }
    #expect(panel.isVisible && panel.alphaValue == 1)
    bar.expect(false)
    await eventually { !panel.isVisible }
    #expect(!bar.isShown && view.surface.width == BarView.width, "ready for the next time")
}

@Test func losingTheKeyboardClosesUpToo() async throws {
    let (bar, panel, view) = try onScreen()
    bar.show()
    await eventually { view.surface.width == BarView.width }
    bar.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    #expect(!bar.isShown && !panel.canBecomeKey)
    #expect(view.hitTest(NSPoint(x: view.surface.midX, y: view.surface.midY)) == nil, "nothing left to press")
    if !Motion.reduced { await eventually { view.surface.width < BarView.width / 4 } }
    await eventually { !panel.isVisible }
    bar.show()
    #expect(panel.canBecomeKey)
    bar.hide()
    await eventually { !panel.isVisible }
}
