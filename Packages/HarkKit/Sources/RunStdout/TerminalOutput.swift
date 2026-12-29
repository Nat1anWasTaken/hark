import RunCore

/// Turns the bytes a command prints into events: drops colours and cursor
/// codes, and lets `\r` redraw the current line.
struct TerminalOutput {
    static let limit = 1 << 20
    /// Laying out a line costs about the same however short it is.
    static let maxLines = 20_000
    /// Redraws replace each other, so there may be more of them.
    static let maxRedrawn = 16 << 20

    private enum Mode { case text, escape, csi, string, stringEscape }
    private var mode = Mode.text
    private var held: [UInt8] = []
    /// A `\r` that may still turn out to be half of a line break.
    private var returned = false
    private var shown = 0
    private var lines = 0
    private var redrawn = 0
    private(set) var isFull = false

    mutating func add(_ data: some Collection<UInt8>) -> [RunEvent] {
        held.append(contentsOf: data)
        let cut = Self.completeLength(held)
        let s = String(decoding: held[..<cut], as: UTF8.self)
        held.removeFirst(cut)
        return process(s)
    }

    /// Whatever is left when the output ends.
    mutating func finish() -> [RunEvent] {
        defer { held = [] }
        return process(String(decoding: held, as: UTF8.self))
    }

    /// Length up to a character cut in half at the end, if there is one.
    private static func completeLength(_ b: [UInt8]) -> Int {
        for back in 1...3 where back <= b.count {
            let c = b[b.count - back]
            if c & 0xC0 == 0x80 { continue }
            let need = c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : c >= 0xC0 ? 2 : 1
            return need > back ? b.count - back : b.count
        }
        return b.count
    }

    private mutating func process(_ s: String) -> [RunEvent] {
        guard !isFull else { return [] }
        var events: [RunEvent] = []
        var text = ""
        var rewriting = false

        func flush() {
            if rewriting {
                redrawn += text.utf8.count + 1
                // Only the last of several redraws is ever seen.
                if case .rewriteLine? = events.last { events.removeLast() }
                events.append(.rewriteLine(text))
            } else if !text.isEmpty {
                events.append(.text(text))
            }
            text = ""
            rewriting = false
        }

        for c in s.unicodeScalars {
            switch mode {
            case .escape:
                mode = switch c {
                case "[": .csi
                case "]", "P", "_", "^", "X": .string
                // Two-character codes; the ones with an intermediate byte
                // are rare enough to lose a letter to.
                default: .text
                }
                continue
            case .csi:
                if (0x40...0x7E).contains(c.value) { mode = .text }
                continue
            case .string:
                if c == "\u{7}" { mode = .text } else if c == "\u{1B}" { mode = .stringEscape }
                continue
            case .stringEscape:
                mode = c == "\\" ? .text : .string
                continue
            case .text:
                break
            }
            switch c {
            case "\u{1B}":
                mode = .escape
            case "\r":
                returned = true
            case "\n":
                returned = false
                if rewriting { flush() }
                text.append("\n")
            case "\t":
                text.append("\t")
            case _ where c.value < 0x20 || (0x7F...0x9F).contains(c.value):
                break
            default:
                if returned {
                    returned = false
                    if rewriting {
                        redrawn += text.utf8.count + 1
                    } else {
                        // Only what follows the last break belongs to this line.
                        text = text.lastIndex(of: "\n").map { String(text[...$0]) } ?? ""
                        flush()
                        rewriting = true
                    }
                    text = ""
                }
                text.unicodeScalars.append(c)
            }
        }
        flush()

        for case .text(let t) in events {
            shown += t.utf8.count
            lines += t.utf8.count { $0 == UInt8(ascii: "\n") }
        }
        if shown > Self.limit || lines > Self.maxLines || redrawn > Self.maxRedrawn {
            isFull = true
            events.append(.text("\n\n（輸出太長，後面的內容沒有顯示。）"))
        }
        return events
    }
}
