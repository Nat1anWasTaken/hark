import Foundation
import Testing
@testable import Hotkeys

private func open(_ keys: String) -> Shortcut { Shortcut(keys: keys, action: .open) }
private func talk(_ keys: String) -> Shortcut { Shortcut(keys: keys, hold: true, action: .talk) }

private func found(_ shortcuts: Shortcut...) -> [ShortcutProblem.Kind] {
    ShortcutConflicts.find(in: shortcuts).map(\.kind)
}

@Test func whatWorksTogether() {
    #expect(found(open("option+space"), talk("option+space"), open("cmd cmd"), talk("right_option")) == [])
    #expect(found(open("left_option"), open("right_option")) == [])
    #expect(found(open("cmd"), talk("cmd")) == [])
    #expect(found(open("ctrl+k c"), open("ctrl+k d"), open("ctrl+c")) == [])
    #expect(found(talk("ctrl+k"), open("ctrl+k c")) == [])
    #expect(found(open("fn+space"), open("cmd+space")) == [])
}

@Test func whatDoesNot() {
    #expect(found(open("option+space"), open("alt+space")) == [.conflict])
    #expect(found(open("option+space"), open("right_option+space")) == [.conflict])
    #expect(found(talk("cmd cmd"), talk("cmd left_cmd")) == [.conflict])
    #expect(found(open("ctrl+k"), open("ctrl+k c")) == [.conflict])
    #expect(found(open("ctrl+k c"), open("ctrl+k")) == [.conflict])
}

@Test func singleAndDoubleIsOnlyAdvice() throws {
    let list = [open("option+space option+space"), open("option+space")]
    let problem = try #require(ShortcutConflicts.find(in: list).first)
    #expect(problem.kind == .delayed)
    #expect(problem.isAdvisory)
    #expect(problem.indices == [0, 1])
    #expect(problem.shortcuts == list)
    #expect(problem.message.hasPrefix("「⌥Space」會晚一點點"))
    #expect(found(open("cmd"), talk("cmd cmd")) == [.delayed])
    #expect(found(open("cmd cmd cmd"), open("cmd cmd")) == [.delayed])
    // Holding only starts once a double press is out of the question.
    #expect(found(talk("option+space"), open("option+space option+space")) == [])
}

@Test func laterOnesAreLeftOut() {
    // The third would clash with the second, which isn't used itself.
    let list = [open("ctrl+k"), open("ctrl+k c"), open("ctrl+k c d"), open("oops"), open("cmd cmd"), talk("f5"), open("ctrl+ö")]
    let plan = ShortcutPlan(list, canListen: false) { $0.name != "ö" }
    #expect(plan.usable.map(\.index) == [0, 5])
    #expect(plan.problems.map(\.kind) == [.unparsable, .registrationFailed, .conflict, .conflict, .needsInputMonitoring])
    #expect(plan.problems.map(\.indices) == [[3], [6], [0, 1], [0, 2], [4]])
    #expect(plan.problems.allSatisfy { !$0.isAdvisory && $0.message.hasSuffix("。") })
    #expect(ShortcutPlan(list, canListen: true) { _ in true }.usable.map(\.index) == [0, 4, 5, 6])
}

@Test func shortcutsReadFromSettings() throws {
    let json = #"{"keys":"option+space","action":"talk"}"#
    let shortcut = try JSONDecoder().decode(Shortcut.self, from: Data(json.utf8))
    #expect(shortcut == Shortcut(keys: "option+space", action: .talk))
}
