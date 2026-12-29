import Carbon.HIToolbox
import Testing
@testable import Hotkeys

@Test(arguments: [
    ("option+space", "option+space", "⌥Space"),
    ("cmd cmd", "cmd cmd", "⌘ ⌘"),
    ("right_option", "right_option", "右⌥"),
    ("ctrl+k c", "ctrl+k c", "⌃K C"),
    (" Alt+Space   opt+SPACE ", "option+space option+space", "⌥Space ⌥Space"),
    ("shift+command+control+alt+enter", "ctrl+option+shift+cmd+return", "⌃⌥⇧⌘↩"),
    ("space+option", "option+space", "⌥Space"),
    ("cmd+esc", "cmd+escape", "⌘Esc"),
    ("left_alt+up", "left_option+up", "左⌥↑"),
    ("right_command right_control", "right_cmd right_ctrl", "右⌘ 右⌃"),
    ("fn", "fn", "fn"),
    ("fn+space", "fn+space", "fn+Space"),
    ("f5", "f5", "F5"),
    ("shift+f20", "shift+f20", "⇧F20"),
    ("cmd+comma ctrl+plus", "cmd+, ctrl+plus", "⌘, ⌃+"),
    // The keyboard turns these into other keys by itself.
    ("fn+f5", "f5", "F5"),
    ("cmd+fn+left", "cmd+home", "⌘↖"),
])
func parses(_ text: String, _ canonical: String, _ display: String) throws {
    let sequence = try KeySequence(parsing: text)
    #expect(sequence.description == canonical)
    #expect(sequence.display == display)
    #expect(try KeySequence(parsing: canonical) == sequence)
}

@Test(arguments: [
    ("", KeySequence.ParseError.empty),
    ("  ", .empty),
    ("ctrl++k", .missingKey("ctrl++k")),
    ("ctrl+", .missingKey("ctrl+")),
    ("ctrl+foo", .unknownKey("foo")),
    ("f21", .unknownKey("f21")),
    ("left_fn", .unknownKey("left_fn")),
    ("j+k", .severalKeys("j+k")),
    ("cmd+j+k", .severalKeys("cmd+j+k")),
    ("left_cmd+right_cmd", .repeatedModifier("left_cmd+right_cmd")),
    ("a", .blocksKey("A")),
    ("shift+a b", .blocksKey("⇧A")),
])
func rejects(_ text: String, _ error: KeySequence.ParseError) {
    #expect(throws: error) { try KeySequence(parsing: text) }
    #expect(error.localizedDescription.hasSuffix("。"))
}

@Test func onlyModifiersNeedPermission() throws {
    #expect(try KeySequence(parsing: "cmd cmd").needsInputMonitoring)
    #expect(try KeySequence(parsing: "ctrl+k cmd").needsInputMonitoring)
    #expect(try !KeySequence(parsing: "fn+space").needsInputMonitoring)
}

@Test func lettersFollowTheLayout() throws {
    func layout(_ id: String) throws -> KeyboardLayout {
        let list = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, true)
        let sources = try #require(list?.takeRetainedValue() as? [TISInputSource])
        return KeyboardLayout(sources[0])
    }
    let c = try #require(Key(named: "c"))
    let one = try #require(Key(named: "1"))
    let dvorak = try layout("com.apple.keylayout.Dvorak")
    #expect(dvorak.code(for: c) == kVK_ANSI_I)
    #expect(dvorak.key(for: kVK_ANSI_I) == c)
    #expect(try layout("com.apple.keylayout.US").code(for: c) == kVK_ANSI_C)
    // Typing 1 takes ⇧ in France; the key is still where it always is.
    #expect(try layout("com.apple.keylayout.French").code(for: one) == kVK_ANSI_1)
    #expect(KeyboardLayout(nil).code(for: c) == kVK_ANSI_C)
    #expect(try KeyboardLayout(nil).code(for: #require(Key(named: "ö"))) == nil)
}

@Test func leftAndRightAreToldApart() {
    var held = HeldModifiers()
    func change(_ code: Int, _ flags: CGEventFlags) -> Set<Modifier>? {
        held.change(code: code, flags: flags) ? held.down : nil
    }
    let (left, right) = (Modifier(.option, .left), Modifier(.option, .right))
    #expect(change(kVK_RightOption, .maskAlternate) == [right])
    #expect(change(kVK_Option, .maskAlternate) == [left, right])
    #expect(change(kVK_RightOption, .maskAlternate) == [left])
    #expect(change(kVK_CapsLock, [.maskAlternate, .maskAlphaShift]) == nil)
    // Even if the release of ⌥ was missed.
    #expect(change(kVK_Shift, .maskShift) == [Modifier(.shift, .left)])
}
