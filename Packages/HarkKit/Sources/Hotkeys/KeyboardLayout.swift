import Carbon.HIToolbox

/// Which key types which character.
struct KeyboardLayout: Equatable {
    private var characters: [Int: Character] = [:]
    private var codes: [Character: Int] = [:]

    /// The layout for Latin letters. Zhuyin and other input methods don't
    /// have one themselves, so asking for the current one wouldn't do.
    static func current() -> KeyboardLayout {
        KeyboardLayout(TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue())
    }

    init(_ source: TISInputSource?) {
        guard let source, let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for code in Self.ansi.indices {
                var dead: UInt32 = 0
                var length = 0
                var units = [UniChar](repeating: 0, count: 4)
                UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, units.count, &length, &units)
                guard let typed = String(utf16CodeUnits: units, count: length).lowercased().first,
                      Key(character: typed)?.character != nil else { continue }
                characters[code] = typed
                if codes[typed] == nil { codes[typed] = code }
            }
        }
    }

    /// Nil if this layout has no such key.
    func code(for key: Key) -> Int? {
        if let code = key.fixedCode { return code }
        guard let character = key.character else { return nil }
        return codes[character] ?? Self.ansi.firstIndex(of: character)
    }

    func key(for code: Int) -> Key? {
        Key(code: code) ?? (characters[code] ?? (Self.ansi.indices.contains(code) ? Self.ansi[code] : nil)).flatMap(Key.init(character:))
    }

    /// What each key code types on a US keyboard, by key code.
    private static let ansi = Array("asdfhgzxcv§bqweryt123465=97-80]ou[ip\rlj'k;\\,/nm.\t `")
}
