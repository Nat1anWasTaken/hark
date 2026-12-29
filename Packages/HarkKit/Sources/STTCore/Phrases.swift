/// For services that settle text in small pieces, parts of words with their
/// own leading spaces. Pieces are held until a sentence ends, so what comes
/// out is whole phrases that can be joined with others.
public struct Phrases: Sendable {
    private var held = ""

    public init() {}

    public static func endsSentence(_ text: String) -> Bool {
        text.last { !$0.isWhitespace }.map { ".?!。？！…".contains($0) } ?? false
    }

    /// Add a settled piece; sends the phrase once it's complete.
    public mutating func push(_ text: String, _ sink: EventSink) {
        held += text
        if Self.endsSentence(text) { flush(sink) }
    }

    /// Send whatever is held.
    public mutating func flush(_ sink: EventSink) {
        guard !held.isEmpty else { return }
        sink.final(held)
        held = ""
    }

    /// What's held followed by text still being worked out.
    public func with(_ interim: String) -> String { held + interim }
}

/// Settled phrases put together the way they'd be written.
public struct Joiner: Sendable, Equatable {
    public private(set) var text = ""
    public init() {}

    public mutating func add(_ next: String) { text = Self.join(text, next) }

    /// With a space between, unless both sides are Chinese or Japanese, or
    /// the next one starts with a mark that ends the last.
    public static func join(_ a: String, _ b: String) -> String {
        let b = String(b.drop(while: \.isWhitespace))
        guard let l = a.unicodeScalars.last, let r = b.unicodeScalars.first else { return a + b }
        let close = isCJK(l) && isCJK(r) || l.properties.isWhitespace || ".,!?;:%)".unicodeScalars.contains(r)
        return a + (close ? "" : " ") + b
    }

    static func isCJK(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF: true
        default: false
        }
    }
}
