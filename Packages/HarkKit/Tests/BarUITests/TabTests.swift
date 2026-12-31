import AppKit
import RunCore
import Testing
@testable import BarUI

/// A bar that's open as far as it knows, where each prompt says what its
/// agent does.
private final class Tabs {
    let bar = BarController()
    let view: BarView
    let panel: BarPanel
    var sent: [(tab: Int, text: String)] = []
    var fresh: [Int] = [], forgotten: [Int] = []
    var sessions: [ScriptedSession] = []
    var draft: String { view.prompt.string }

    init() throws {
        panel = try #require(Mirror(reflecting: bar).descendant("panel") as? BarPanel)
        view = try #require(panel.contentView as? BarView)
        bar.appears = false
        bar.readingTime = 0
        bar.goesOn = { _ in true }
        bar.onFresh = { [unowned self] in fresh.append($0) }
        bar.onForget = { [unowned self] in forgotten.append($0) }
        bar.onSubmit = { [unowned self] text in
            sent.append((bar.tab, text))
            let steps: [ScriptedSession.Step] = switch text.split(separator: " ").first {
            case "quick": [.emit(.text("answer to \(text)")), .emit(.finished)]
            case "soon": [.emit(.steerable), .wait(.milliseconds(60)), .emit(.text("answer to \(text)")), .emit(.finished)]
            case "fail": [.wait(.milliseconds(40)), .emit(.failed("broken"))]
            case "ask": [.wait(.milliseconds(20)), .emit(.permission(.init(id: "p", title: "may I \(text)", options: [.init(id: "yes", label: "Yes", kind: .allowOnce)]))), .wait(.seconds(60))]
            case "silent": [.emit(.steerable), .wait(.seconds(60))]
            default: [.emit(.steerable), .emit(.text("working on \(text)")), .wait(.seconds(60))]
            }
            sessions.append(ScriptedSession(steps))
            return sessions.last!
        }
        bar.show()
    }

    func wait(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    func send(_ text: String) { bar.type(text); bar.submit() }

    @discardableResult func key(_ characters: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = .command, isRepeat: Bool = false) -> Bool {
        panel.onKeyEquivalent(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code
        )!)
    }
}

@Test func agentsWorkSideBySide() async throws {
    let t = try Tabs()
    t.send("long one")
    let first = t.bar.tab
    await t.wait { t.bar.contents.contains("working on long one") }
    t.key("t", 17)
    #expect(t.bar.tab != first && t.fresh == [t.bar.tab] && t.bar.isRunning(first) && !t.bar.isRunning)
    t.send("long two")
    await t.wait { t.bar.contents.contains("working on long two") }
    #expect(!t.bar.contents.contains("one"))
    #expect(t.bar.names == ["long one", "long two"])

    // What's said goes to the one on show, and only that one.
    t.key("1", 18)
    #expect(t.bar.tab == first && t.bar.contents == "working on long one\n")
    t.send("and more")
    #expect(t.sent.count == 2, "it was told, not started")
    t.key(".", 47)
    await t.wait { !t.bar.isRunning(first) }
    #expect(t.bar.states == ["", "進行中"])
}

@Test func theKeysOfTabs() throws {
    let t = try Tabs()
    #expect(t.key("t", 17) && t.bar.names.count == 1, "there's an empty one already")
    for i in 1...4 { if i > 1 { t.key("t", 17) }; t.send("long \(i)") }
    #expect(t.bar.names.count == 4)
    func on(_ i: Int) -> Bool { t.draft == "" && t.bar.names[i - 1] == "long \(i)" && t.sent[i - 1].tab == t.bar.tab }
    t.bar.pick(1)
    t.key("\t", 48, .control)
    #expect(t.sent[1].tab == t.bar.tab)
    t.key("\t", 48, [.control, .shift])
    t.key("\t", 48, [.control, .shift])
    #expect(t.sent[3].tab == t.bar.tab, "round the end")
    t.key("\"", 20)
    #expect(t.sent[2].tab == t.bar.tab, "by its place on the keyboard")
    t.key("9", 25)
    #expect(t.sent[3].tab == t.bar.tab, "9 is the last one")
    t.key("8", 28)
    #expect(t.sent[3].tab == t.bar.tab, "there's no eighth")
    t.key("t", 17, isRepeat: true)
    #expect(t.bar.names.count == 4)
    #expect(!t.key("c", 8), "left to the text")
}

@Test func draftsStayWithTheirTab() async throws {
    let t = try Tabs()
    t.send("long a")
    await t.wait { t.view.prompt.isEditable }
    t.bar.type("half a thought")
    t.view.prompt.selection = NSRange(location: 4, length: 0)
    t.bar.newTab()
    #expect(t.draft.isEmpty)
    t.bar.type("other")
    t.bar.pick(1)
    #expect(t.draft == "half a thought" && t.view.prompt.selection.location == 4)
    t.bar.pick(2)
    #expect(t.draft == "other")
}

@Test func spokenWordsStayWhereTheyWereSaid() async throws {
    let t = try Tabs()
    t.send("long a")
    await t.wait { t.draft.isEmpty }
    let first = t.bar.tab
    t.bar.newTab()
    t.bar.setListening(true)
    t.bar.setDictation(finalized: "quick", volatile: " words")
    t.bar.pick(1)
    #expect(!t.bar.isListening && t.draft.isEmpty)
    t.bar.setDictation(finalized: "late", volatile: "")
    #expect(t.draft.isEmpty)
    t.bar.pick(2)
    #expect(t.draft == "quick words" && t.sent.count == 1)
    // Enter was pressed, so going elsewhere doesn't keep them from going.
    t.bar.setListening(true)
    t.bar.submit()
    t.bar.pick(1)
    #expect(t.sent.count == 2 && t.sent[1].tab != first)
}

@Test func closingSomethingAtWorkTakesTwo() async throws {
    let t = try Tabs()
    t.send("long a")
    t.bar.newTab()
    t.send("long b")
    let second = t.bar.tab
    await t.wait { t.bar.contents.contains("working on long b") }
    t.key("w", 13)
    #expect(t.bar.isRunning(second) && t.bar.contents.contains("⌘W"))
    t.key("w", 13, isRepeat: true)
    #expect(t.bar.isOpen(second), "held down isn't twice")
    t.key("w", 13)
    #expect(!t.bar.isOpen(second) && !t.bar.isRunning(second) && t.bar.names == ["long a"])

    t.key("t", 17, [.command, .shift])
    #expect(t.bar.tab == second && t.bar.contents.contains("working on long b") && !t.bar.isRunning)
    #expect(t.forgotten.isEmpty)
}

@Test func changingOnesMindLeavesItAtWork() async throws {
    let t = try Tabs()
    t.send("long a")
    await t.wait { t.view.prompt.isEditable }
    t.key("w", 13)
    t.bar.type("no, go on")
    t.view.prompt.onEdit()
    #expect(!t.bar.contents.contains("⌘W"))
    t.key("w", 13)
    #expect(t.bar.isRunning, "that's the first time again")
}

@Test func aClosedTabGivesItsPromptBack() async throws {
    let t = try Tabs()
    t.send("silent words")
    await t.wait { t.draft.isEmpty }
    t.key("w", 13); t.key("w", 13)
    #expect(!t.bar.isShown && !t.bar.isBall && t.bar.names.count == 1, "the last one closes the bar too")
    t.bar.show()
    #expect(t.draft.isEmpty && t.fresh.contains(t.bar.tab))
    t.bar.reopenTab()
    #expect(t.draft == "silent words" && t.bar.names.count == 1)
}

@Test func questionsWaitInTheirOwnTab() async throws {
    let t = try Tabs()
    t.send("ask a")
    t.bar.newTab()
    t.send("ask b")
    await t.wait { t.bar.states == ["需要你的同意", "需要你的同意"] }
    #expect(t.bar.question?.title == "may I ask b")
    // Both agents call theirs "p".
    t.bar.pick(1)
    #expect(t.bar.question?.title == "may I ask a" && t.view.permission.request?.title == "may I ask a")
    t.bar.allow()
    #expect(t.bar.states == ["進行中", "需要你的同意"])
    try await Task.sleep(for: .milliseconds(30))
    t.bar.pick(2)
    #expect(t.view.footer == .permission)
}

@Test func answersStillCannotBeGivenTooSoonAfterSwitching() async throws {
    let t = try Tabs()
    t.send("ask a")
    t.bar.newTab()
    await t.wait { t.bar.states.first == "需要你的同意" }
    t.bar.readingTime = 5
    t.bar.pick(1)
    t.bar.allow()
    #expect(t.bar.question != nil)
}

@Test func resultsElsewhereAreMarkedUntilSeen() async throws {
    let t = try Tabs()
    t.send("soon a")
    t.bar.newTab()
    t.bar.type("busy here")
    await t.wait { t.bar.states.first == "完成" }
    #expect(t.draft == "busy here" && !t.bar.contents.contains("answer"), "nothing changes by itself")
    t.bar.pick(1)
    #expect(t.bar.states == ["", ""] && t.bar.contents.contains("answer to soon a"))
}

@Test func theBallSpeaksForAll() async throws {
    let t = try Tabs()
    t.send("long a")
    t.bar.newTab()
    t.send("long b")
    t.bar.hide()
    #expect(t.bar.isBall && t.bar.ballText == "2 個進行中" && t.view.ball.workers == 2)
    t.bar.show()
    t.bar.newTab()
    t.send("soon c")
    let third = t.bar.tab
    t.bar.hide()
    #expect(t.view.ball.workers == 3)
    await t.wait { t.bar.ballText == "soon c\nanswer to soon c" }
    #expect(t.view.ball.state == .done && t.view.ball.workers == 2, "the others go on")
    t.view.ball.onPress()
    #expect(t.bar.tab == third && t.bar.isShown)
    t.bar.newTab()
    t.send("ask d")
    t.bar.hide()
    await t.wait { t.view.ball.state == .waiting }
    #expect(t.bar.ballText.hasPrefix("ask d\nmay I") && t.view.ball.workers == 2)
}

@Test func theBallLeadsBackToWhereItWasClosed() async throws {
    let t = try Tabs()
    t.bar.open("x")
    t.send("long a")
    t.bar.newTab()
    t.send("quick b")
    let second = t.bar.tab
    await t.wait { !t.bar.isRunning }
    t.bar.hide()
    #expect(t.bar.isBall && t.view.ball.workers == 1)
    t.view.ball.onPress()
    #expect(t.bar.tab == second, "not the one at work")
    t.bar.hide()
    t.bar.open("x")
    #expect(t.bar.tab == second)

    // Something half written is worth going back to as well.
    t.bar.newTab()
    let third = t.bar.tab
    t.bar.type("half a thought")
    t.bar.hide()
    t.view.ball.onPress()
    #expect(t.bar.tab == third && t.draft == "half a thought")
    t.bar.hide()
    t.bar.open("x")
    #expect(t.bar.tab == third && t.draft == "half a thought")
}

@Test func whatWentWrongComesBeforeWhatIsDone() async throws {
    let t = try Tabs()
    t.send("soon a")
    t.bar.newTab()
    t.send("fail b")
    t.bar.newTab()
    t.send("soon c")
    t.bar.hide()
    await t.wait { !t.bar.isRunning && t.bar.states.allSatisfy { !$0.isEmpty && $0 != "進行中" } }
    #expect(t.bar.isBall && t.bar.ballText == "fail b\nbroken")
    t.view.ball.onPress()
    #expect(t.bar.contents.contains("broken"))
    t.bar.hide()
    #expect(t.bar.isBall && t.bar.ballText == "2 個完成", "nobody has seen those")
    t.bar.show(); t.bar.pick(1); t.bar.pick(3)
    t.bar.hide()
    #expect(!t.bar.isBall)
}

@Test func theListKeepsTheOrderOfTheTabs() async throws {
    let t = try Tabs()
    t.send("long a")
    t.bar.newTab()
    t.send("ask b")
    t.bar.newTab()
    await t.wait { t.bar.states[1] == "需要你的同意" }
    let rows = t.view.ball.onList()
    #expect(rows.map(\.title) == ["long a", "ask b"], "an empty tab isn't worth a row")
    #expect(rows.map(\.state) == [.working, .waiting] && rows[1].detail == "may I ask b")
    t.bar.hide()
    t.view.ball.onPick(rows[0].id)
    #expect(t.bar.isShown && t.bar.tab == rows[0].id)
}

@Test func readConversationsMakeRoomOnceTheyAreOver() async throws {
    let t = try Tabs()
    var goesOn = true
    t.bar.goesOn = { _ in goesOn }
    t.bar.open("x")
    t.send("quick a")
    await t.wait { !t.bar.isRunning }
    t.bar.newTab()
    t.send("quick b")
    await t.wait { !t.bar.isRunning }
    t.bar.hide(); t.bar.show()
    #expect(t.bar.names == ["quick a", "quick b"])
    goesOn = false
    t.bar.pick(1)
    #expect(t.bar.names.count == 2 && t.bar.contents.contains("quick a"), "not while the bar is open")
    t.bar.hide(); t.bar.show()
    #expect(t.bar.names == ["新對話"] && t.forgotten.count == 1)
}

@Test func anEmptyTabIsNothingToGoBackTo() throws {
    let t = try Tabs()
    t.bar.open("x")
    t.send("long a")
    let first = t.bar.tab
    t.bar.newTab()
    #expect(t.bar.owner == "x")
    t.bar.hide()
    t.bar.open("x")
    #expect(t.bar.tab == first && t.bar.names == ["long a"])
    t.bar.newTab()
    t.bar.hide(); t.bar.show()
    #expect(t.bar.tab == first)
    t.bar.hide()
    t.bar.open("y")
    #expect(t.bar.owner == "y" && t.bar.isRunning(first) && !t.bar.isRunning)
}

@Test func agentsMayNameTheirTab() async throws {
    let t = try Tabs()
    t.send("silent words that go on and on")
    let first = t.bar.tab
    t.bar.newTab()
    t.bar.rename(tab: first, "Short name")
    #expect(t.bar.names == ["Short name", "新對話"])
    t.bar.pick(1)
    t.bar.stop()
    await t.wait { !t.bar.isRunning }
    #expect(t.bar.names[0] == "Short name")
    t.send("quick next")
    #expect(t.bar.names[0] == "Short name", "the conversation goes on")
}

@Test func theStripIsOnlyThereForAChoice() throws {
    let t = try Tabs()
    t.view.frame = NSRect(x: 0, y: 0, width: 720, height: 640)
    t.view.snap()
    let height = t.view.surface.height
    t.send("long a")
    t.bar.newTab()
    t.view.snap()
    #expect(t.view.surface.height == height + TabStrip.height)
    for i in 0..<12 { t.send("long and rather wordy \(i)"); t.bar.newTab() }
    let frames = t.view.strip.tabs.compactMap { t.view.strip.frame(of: $0.id) }
    #expect(frames.count == 14 && frames.last!.maxX <= BarView.width)
    #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxX < $1.minX })
}

@Test func anInvisibleTabNeedsNoFrames() {
    let v = TranscriptView(frame: NSRect(x: 0, y: 0, width: 596, height: 400))
    var asked = 0
    v.needsFrames = { asked += 1 }
    v.isPaused = true
    for i in 0..<100 { v.add(.text("\(i) ")) }
    #expect(asked == 0 && !v.isDrained && v.plainText.hasSuffix("99"))
    v.isPaused = false
    v.drain()
    #expect(v.contentHeight > 0 && v.plainText.hasSuffix("99"))
}
