import AppKit
import Carbon.HIToolbox
import Testing
@testable import Hotkeys

/// Makes the events a settings screen would pass on. They are never posted.
private final class Hand {
    let recorder = ShortcutRecorder(layout: KeyboardLayout(nil))
    var time = 1000.0
    var flags: NSEvent.ModifierFlags = []
    var changes: [String] = []
    var results: [Result<ShortcutRecorder.Recording, KeySequence.ParseError>] = []

    init() {
        recorder.onChange = { [unowned self] in changes.append($0.sequence.description) }
        recorder.onFinish = { [unowned self] in results.append($0) }
    }

    func send(_ type: NSEvent.EventType, _ code: Int, repeats: Bool = false) {
        recorder.handle(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: repeats, keyCode: UInt16(code))!)
        time += 0.05
    }

    func change(_ code: Int, _ new: NSEvent.ModifierFlags) { flags = new; send(.flagsChanged, code) }
    func press(_ code: Int) { send(.keyDown, code); send(.keyUp, code) }

    /// The keys and "hold", as they would be saved.
    var result: String? {
        guard case .success(let recording)? = results.last else { return nil }
        return recording.sequence.description + (recording.hold ? " hold" : "")
    }
}

@Test func recordsACombination() {
    let hand = Hand()
    hand.change(kVK_Option, .option)
    hand.press(kVK_Space)
    hand.change(kVK_Option, [])
    #expect(hand.changes == ["option+space"])
    #expect(hand.results.isEmpty)
    hand.recorder.finish(hold: false)
    #expect(hand.result == "option+space")
}

@Test func recordsADoublePress() {
    let hand = Hand()
    hand.change(kVK_Option, .option)
    hand.press(kVK_Space)
    hand.press(kVK_Space)
    #expect(hand.changes == ["option+space", "option+space option+space"])
    // Too slow to work as a triple, so it begins again.
    hand.time += 0.5
    hand.press(kVK_Space)
    #expect(hand.changes.last == "option+space")
}

@Test func recordsAHold() {
    let hand = Hand()
    hand.change(kVK_Option, .option)
    hand.send(.keyDown, kVK_Space)
    hand.time += 0.3
    hand.send(.keyDown, kVK_Space, repeats: true)
    hand.time += 0.3
    hand.send(.keyUp, kVK_Space)
    #expect(hand.result == "option+space hold")
}

@Test func recordsModifiersAlone() {
    let hand = Hand()
    for _ in 0..<2 { hand.change(kVK_Command, .command); hand.change(kVK_Command, []) }
    hand.recorder.finish(hold: false)
    #expect(hand.result == "cmd cmd")
    hand.change(kVK_RightOption, .option)
    hand.time += 0.6
    hand.change(kVK_RightOption, [])
    #expect(hand.result == "right_option hold")
    hand.change(kVK_Control, .control)
    hand.change(kVK_Option, [.control, .option])
    hand.change(kVK_Control, .option)
    hand.change(kVK_Option, [])
    hand.recorder.finish(hold: false)
    #expect(hand.result == "ctrl+option")
}

@Test func recordsSteps() {
    let hand = Hand()
    hand.change(kVK_Control, .control)
    // Slowly at first, which isn't a hold of ⌃.
    hand.time += 0.6
    hand.press(kVK_ANSI_K)
    hand.change(kVK_Control, [])
    hand.time += 0.4
    hand.press(kVK_ANSI_C)
    hand.recorder.finish(hold: false)
    #expect(hand.result == "ctrl+k c")
}

@Test func recordsFnOnlyWhenItIsHeld() {
    let hand = Hand()
    // Arrows and F-keys claim fn all the time.
    hand.flags = [.function, .command]
    hand.press(kVK_LeftArrow)
    hand.recorder.finish(hold: false)
    #expect(hand.result == "cmd+left")
    hand.change(kVK_Function, .function)
    hand.press(kVK_Space)
    hand.change(kVK_Function, [])
    hand.recorder.finish(hold: false)
    #expect(hand.result == "fn+space")
}

@Test func refusesKeysThatWouldBlockTyping() {
    let hand = Hand()
    hand.press(kVK_ANSI_A)
    hand.press(kVK_ANSI_Keypad5)
    #expect(hand.results == [.failure(.blocksKey("A")), .failure(.unsupportedKey)])
    // And is ready for the next try.
    hand.press(kVK_F5)
    hand.recorder.finish(hold: false)
    #expect(hand.result == "f5")
}
