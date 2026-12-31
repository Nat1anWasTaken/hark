import Foundation
import Testing
@testable import Hotkeys

/// Plays keys to the machine, waking it at its deadlines as the center does.
/// "0↓" is a press of the first shortcut, "[0" and "0]" a hold of it.
private struct Player {
    var machine: GestureMachine
    var time = 0.0
    var activity: UInt32 = 0
    var held: Set<Modifier> = []
    var log: [String] = []

    /// A "~" in front means hold.
    init(_ shortcuts: String...) {
        machine = GestureMachine(shortcuts.map {
            let hold = $0.hasPrefix("~")
            return .init(steps: try! KeySequence(parsing: hold ? String($0.dropFirst()) : $0).steps, hold: hold)
        })
    }

    var now: GestureMachine.Moment { .init(time: time, activity: activity) }

    mutating func note(_ triggers: [GestureMachine.Trigger]) {
        for t in triggers {
            let what = switch t.phase {
            case .pressed: "\(t.entry)↓"
            case .holdBegan: "[\(t.entry)"
            case .holdEnded: "\(t.entry)]"
            }
            log.append("\(what) \(Int((time * 1000).rounded()))")
        }
    }

    mutating func wait(_ ms: Int) {
        let end = time + Double(ms) / 1000
        while let deadline = machine.deadline, deadline <= end {
            time = max(time, deadline)
            note(machine.advance(to: now))
        }
        time = end
    }

    static func hotKey(_ keys: String) -> HotKey { KeyStep(parsed(keys).modifiers, parsed(keys).key).hotKey! }
    static func parsed(_ keys: String) -> KeyStep {
        // Behind another step, so that single letters are accepted.
        try! KeySequence(parsing: "f1 " + keys).steps[1]
    }

    /// Pressed only if the system would have told us about it.
    mutating func down(_ keys: String) {
        activity += 1
        if machine.armed.contains(Self.hotKey(keys)) { note(machine.pressed(Self.hotKey(keys), held: held, at: now)) }
    }

    mutating func up(_ keys: String) { note(machine.released(Self.hotKey(keys), at: now)) }
    mutating func press(_ keys: String, for ms: Int = 50) { down(keys); wait(ms); up(keys) }

    mutating func hold(_ names: String) {
        held = Set(names.split(separator: "+").map {
            let m = Modifier(named: String($0))!
            return m.kind == .fn ? m : Modifier(m.kind, m.side ?? .left)
        })
        note(machine.modifiers(held, at: now))
    }

    mutating func tap(_ names: String, for ms: Int = 50) { hold(names); wait(ms); hold("") }
}

@Test func aPressFiresAtOnce() {
    var p = Player("option+space", "ctrl+b")
    p.press("option+space", for: 900)
    p.press("ctrl+b")
    #expect(p.log == ["0↓ 0", "1↓ 900"])
    #expect(p.machine.deadline == nil)
}

@Test func pressAndHoldOnOneKey() {
    var p = Player("option+space", "~option+space")
    p.press("option+space", for: 100)
    p.wait(1000)
    p.press("option+space", for: 700)
    #expect(p.log == ["0↓ 0", "0↓ 1100", "[1 1350", "1] 1800"])
}

@Test func aSinglePressWaitsForADouble() {
    var p = Player("option+space", "option+space option+space")
    p.press("option+space")
    p.wait(1000)
    p.press("option+space")
    p.wait(100)
    p.press("option+space")
    p.wait(1000)
    #expect(p.log == ["0↓ 250", "1↓ 1200"])
}

@Test func anotherShortcutEndsTheWait() {
    var p = Player("option+space", "option+space option+space", "ctrl+b")
    p.press("option+space")
    p.wait(50)
    p.press("ctrl+b")
    #expect(p.log == ["0↓ 100", "2↓ 100"])
}

@Test func singleDoubleAndHoldTogether() {
    var p = Player("option+space", "option+space option+space", "~option+space")
    p.press("option+space", for: 400)
    #expect(p.log == ["0↓ 250", "[2 250", "2] 400"])
}

@Test func modifierTaps() {
    var p = Player("cmd", "cmd cmd", "cmd cmd cmd")
    p.tap("cmd")
    p.wait(1000)
    p.tap("cmd"); p.wait(100); p.tap("right_cmd")
    p.wait(1000)
    p.tap("cmd"); p.wait(100); p.tap("cmd"); p.wait(100); p.tap("cmd")
    #expect(p.log == ["0↓ 300", "1↓ 1500", "2↓ 2600"])
}

@Test func aModifierOnItsOwnMayBeSlow() {
    var p = Player("fn", "ctrl+b", "~right_option")
    p.tap("fn", for: 900)
    #expect(p.log == ["0↓ 900"])
    #expect(p.machine.deadline == nil)
    // Still not a tap if it was used for something else.
    p.hold("fn"); p.wait(500); p.activity += 1; p.wait(500); p.hold("")
    p.hold("fn"); p.wait(500); p.machine.spoil(); p.wait(500); p.hold("")
    #expect(p.log.count == 1)
}

@Test func aSlowTapIsNoTapIfTheKeyDoesMore() {
    for other in ["~cmd", "cmd cmd", "ctrl+k cmd"] {
        var p = Player("cmd", other)
        p.tap("cmd", for: 600)
        p.wait(1000)
        #expect(!p.log.contains { $0.hasPrefix("0↓") })
        p.tap("cmd")
        p.wait(1000)
        #expect(p.log.filter { $0.hasPrefix("0↓") }.count == 1)
    }
}

@Test func slowTapsAreNotADouble() {
    var p = Player("cmd cmd")
    p.tap("cmd"); p.wait(300); p.tap("cmd")
    p.wait(1000)
    p.tap("cmd", for: 300); p.wait(50); p.tap("cmd")
    #expect(p.log == [])
    // The second may begin just in time and end later.
    p.wait(1000)
    p.tap("cmd"); p.wait(240); p.tap("cmd", for: 200)
    #expect(p.log.count == 1)
}

@Test func usingAModifierIsNotATap() {
    var p = Player("cmd", "cmd cmd", "~cmd")
    // ⌘C ⌘C, then ⌘ kept down while pressing C.
    for _ in 0..<2 { p.hold("cmd"); p.wait(40); p.activity += 1; p.wait(40); p.hold(""); p.wait(60) }
    p.hold("cmd"); p.wait(100); p.activity += 1; p.wait(500); p.hold("")
    // ⌘⇧ pressed and let go.
    p.hold("cmd"); p.wait(20); p.hold("cmd+shift"); p.wait(20); p.hold("shift"); p.wait(20); p.hold("")
    // Caps Lock doesn't count as a key press for the system.
    p.hold("cmd"); p.machine.spoil(); p.wait(20); p.hold("")
    p.wait(1000)
    #expect(p.log == [])
    #expect(p.machine.deadline == nil)
}

@Test func typingBetweenTapsBreaksADouble() {
    var p = Player("cmd cmd")
    p.tap("cmd"); p.wait(50); p.activity += 1; p.wait(50); p.tap("cmd")
    #expect(p.log == [])
    p.wait(50); p.tap("cmd")
    #expect(p.log.count == 1)
}

@Test func ourOwnHotKeysAreNotTaps() {
    var p = Player("option+space", "option option", "~option")
    p.hold("option"); p.wait(50); p.press("option+space"); p.wait(400); p.hold("")
    p.tap("option")
    p.wait(1000)
    #expect(p.log == ["0↓ 50"])
}

@Test func holdingAModifier() {
    var p = Player("~right_option", "cmd")
    p.tap("right_option", for: 200)
    p.tap("option", for: 600)
    #expect(p.log == [])
    // Another modifier in the middle doesn't end it.
    p.hold("right_option"); p.wait(300); p.hold("right_option+shift"); p.wait(100)
    p.hold("shift"); p.wait(100); p.hold("")
    #expect(p.log == ["[0 1050", "0] 1200"])
}

@Test func holdingTwoModifiers() {
    var p = Player("~ctrl+option")
    p.hold("ctrl"); p.wait(500); p.hold("ctrl+option"); p.wait(500); p.hold("ctrl"); p.wait(500); p.hold("")
    #expect(p.log == ["[0 750", "0] 1000"])
}

@Test func doubleTapAndHold() {
    var p = Player("cmd", "~cmd cmd")
    p.tap("cmd"); p.wait(100); p.tap("cmd", for: 600)
    #expect(p.log == ["[1 400", "1] 750"])
}

@Test func sidesOfACombination() {
    var p = Player("right_option+space")
    p.hold("option"); p.press("option+space"); p.hold("")
    #expect(p.log == [])
    p.hold("right_option"); p.press("option+space"); p.hold("")
    #expect(p.log.count == 1)
}

@Test func stepsOneAfterAnother() {
    var p = Player("ctrl+k c", "~ctrl+k d", "ctrl+b")
    let idle = p.machine.armed
    #expect(idle == [Player.hotKey("ctrl+k"), Player.hotKey("ctrl+b")])
    p.press("c")
    p.press("ctrl+k")
    #expect(p.machine.armed == idle.union([Player.hotKey("c"), Player.hotKey("d")]))
    p.wait(500)
    p.down("c")
    // Still ours until released, or it would repeat into the app in front.
    #expect(p.machine.armed == idle.union([Player.hotKey("c")]))
    p.wait(400)
    p.up("c")
    #expect(p.machine.armed == idle)
    p.press("ctrl+k"); p.wait(100); p.press("d", for: 500)
    #expect(p.log == ["0↓ 600", "[1 1400", "1] 1650"])
}

@Test func stepsTimeOut() {
    var p = Player("ctrl+k c", "ctrl+b")
    let idle = p.machine.armed
    p.press("ctrl+k")
    p.wait(949)
    #expect(p.machine.armed != idle)
    p.wait(1)
    #expect(p.machine.armed == idle)
    #expect(p.machine.deadline == nil)
    p.press("c")
    // Something else in between starts over.
    p.press("ctrl+k"); p.press("ctrl+b"); p.press("c")
    #expect(p.log == ["1↓ 1100"])
}

@Test func aModifierThenACombination() {
    var p = Player("cmd ctrl+k", "ctrl+k cmd")
    p.tap("cmd"); p.wait(100)
    p.hold("ctrl"); p.wait(50); p.press("ctrl+k"); p.hold("")
    #expect(p.log == ["0↓ 200"])
    p.wait(2000)
    p.hold("ctrl"); p.press("ctrl+k"); p.hold(""); p.wait(100); p.tap("cmd")
    #expect(p.log.count == 2)
}

@Test func aLostReleaseHealsItself() {
    var p = Player("option+space", "~option+space")
    p.down("option+space"); p.wait(500)
    p.down("option+space"); p.wait(100); p.up("option+space")
    #expect(p.log == ["0↓ 0", "[1 250", "1] 500", "0↓ 500"])
}

@Test func stoppingEndsHolds() {
    var p = Player("~option+space")
    p.down("option+space"); p.wait(300)
    p.note(p.machine.reset())
    p.up("option+space")
    #expect(p.log == ["[0 250", "0] 300"])
}

/// Whatever is pressed, once everything is let go nothing may be left: no
/// timer, no extra hot key, no hold that keeps the microphone on.
@Test func nothingIsLeftBehind() {
    var seed: UInt64 = 7
    func random(_ n: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(n))
    }
    let keys = ["option+space", "ctrl+k", "c", "ctrl+b"]
    let modifiers = ["cmd", "right_option", "ctrl", "ctrl+option", "cmd+shift", ""]
    var triggers = 0
    for _ in 0..<300 {
        var p = Player("option+space", "~option+space", "option+space option+space", "ctrl+k c", "~ctrl+k c c",
                       "cmd", "cmd cmd", "~cmd cmd", "~right_option", "~ctrl+option", "cmd ctrl+k", "ctrl+b cmd")
        let idle = p.machine.armed
        for _ in 0..<40 {
            switch random(5) {
            case 0: p.down(keys[random(4)])
            case 1: p.up(keys[random(4)])
            case 2, 3: p.hold(modifiers[random(6)])
            default: p.activity += 1
            }
            #expect(p.machine.armed.isSuperset(of: idle))
            p.wait(random(4) * 90)
        }
        p.hold("")
        keys.forEach { p.up($0) }
        p.wait(2000)
        #expect(p.machine.armed == idle)
        #expect(p.machine.deadline == nil)
        #expect(p.log.filter { $0.hasPrefix("[") }.count == p.log.filter { $0.contains("]") }.count)
        triggers += p.log.count
    }
    #expect(triggers > 1000)
}

@Test func modifiersPromiseAShortcutUntilAnotherKey() {
    var p = Player("fn", "right_option", "ctrl+b")
    #expect(p.machine.promised(at: p.now).isEmpty)
    p.hold("fn")
    #expect(p.machine.promised(at: p.now) == [0])
    p.wait(2000)
    #expect(p.machine.promised(at: p.now) == [0], "a slow tap counts")
    p.activity += 1
    #expect(p.machine.promised(at: p.now).isEmpty, "it was fn and something")
    p.hold("")
    #expect(p.log.isEmpty)

    p.hold("ctrl")
    #expect(p.machine.promised(at: p.now).isEmpty)
    p.hold(""); p.hold("fn"); p.hold("fn+shift")
    #expect(p.machine.promised(at: p.now).isEmpty)
    p.hold(""); p.hold("fn"); p.hold("")
    #expect(p.machine.promised(at: p.now).isEmpty && p.log.count == 1)
}

@Test func aPromiseEndsWhenATapWouldBeTooSlow() {
    var p = Player("fn", "fn fn")
    p.hold("fn")
    #expect(p.machine.promised(at: p.now) == [0])
    p.wait(300)
    #expect(p.machine.promised(at: p.now).isEmpty)
}
