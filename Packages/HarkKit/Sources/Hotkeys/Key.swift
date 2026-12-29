import Carbon.HIToolbox

/// A key that isn't a modifier, by the name used in settings.
nonisolated struct Key: Hashable, Sendable {
    let name: String

    init?(named text: String) {
        let text = Key.aliases[text] ?? text
        guard Key.fixed[text] != nil || Key.isCharacter(text) else { return nil }
        name = text
    }

    init?(character: Character) {
        self.init(named: character == "+" ? "plus" : character.lowercased())
    }

    init?(code: Int) {
        guard let found = Key.fixed.first(where: { $0.value.code == code }) else { return nil }
        name = found.key
    }

    /// What the key types. Its key code depends on the keyboard layout.
    var character: Character? {
        if name == "plus" { return "+" }
        return name.count == 1 ? name.first : nil
    }

    /// Keys that are in the same place on every layout.
    var fixedCode: Int? { Key.fixed[name]?.code }
    var symbol: String { Key.fixed[name]?.symbol ?? character.map { $0.uppercased() } ?? name }
    /// Safe to take over without any modifier.
    var isFunctionKey: Bool { name.count > 1 && name.first == "f" && Int(name.dropFirst()) != nil }

    /// With fn held, the keyboard itself sends another key for some keys.
    var withFn: Key? {
        if isFunctionKey { return self }
        if Key.fnPairs.values.contains(name) { return self }
        return Key.fnPairs[name].flatMap(Key.init(named:))
    }

    private static let fnPairs = [
        "left": "home", "right": "end", "up": "page_up", "down": "page_down",
        "delete": "forward_delete", "return": "keypad_enter",
    ]

    private static func isCharacter(_ text: String) -> Bool {
        guard text != "+", text.count == 1, let c = text.first else { return text == "plus" }
        return c.isLetter || c.isNumber || c.isPunctuation || c.isSymbol
    }

    private static let aliases = [
        "enter": "return", "esc": "escape", "backspace": "delete",
        "arrow_left": "left", "arrow_right": "right", "arrow_up": "up", "arrow_down": "down",
        "left_arrow": "left", "right_arrow": "right", "up_arrow": "up", "down_arrow": "down",
        "pageup": "page_up", "pagedown": "page_down",
        "minus": "-", "equal": "=", "comma": ",", "period": ".", "slash": "/", "backslash": "\\",
        "semicolon": ";", "quote": "'", "grave": "`", "backtick": "`", "left_bracket": "[", "right_bracket": "]",
    ]

    private static let fixed: [String: (code: Int, symbol: String)] = {
        var keys: [String: (code: Int, symbol: String)] = [
            "space": (kVK_Space, "Space"), "return": (kVK_Return, "↩"), "tab": (kVK_Tab, "⇥"),
            "escape": (kVK_Escape, "Esc"), "delete": (kVK_Delete, "⌫"), "forward_delete": (kVK_ForwardDelete, "⌦"),
            "left": (kVK_LeftArrow, "←"), "right": (kVK_RightArrow, "→"),
            "up": (kVK_UpArrow, "↑"), "down": (kVK_DownArrow, "↓"),
            "home": (kVK_Home, "↖"), "end": (kVK_End, "↘"),
            "page_up": (kVK_PageUp, "⇞"), "page_down": (kVK_PageDown, "⇟"),
            "keypad_enter": (kVK_ANSI_KeypadEnter, "⌤"),
        ]
        let functionKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        for (i, code) in functionKeys.enumerated() { keys["f\(i + 1)"] = (code, "F\(i + 1)") }
        return keys
    }()
}
