import RunCore

/// The one line that says best what an agent is doing: the step it took last,
/// or the last line of what it has written since.
struct LatestWork {
    /// A line without any line breaks goes on forever; only its end counts.
    private static let longest = 2000

    private var steps: Set<String> = []
    private var step: String?
    /// The line being written, and the one before it, for as long as there's
    /// nothing in the new one.
    private var line = "", before = ""

    /// Whether it's a step, and not something the agent wrote.
    var isStep: Bool { step != nil }

    /// Empty before there's anything to say. What's written comes without its
    /// markup; in a step, that could be part of a command.
    var text: String {
        if isStep { return before }
        for s in [line, before] {
            let plain = MarkdownStyle.summary(String(s.suffix(500)))
            if !plain.isEmpty { return plain }
        }
        return ""
    }

    mutating func add(_ event: RunEvent) {
        switch event {
        case .text(let s):
            let parts = s.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for (i, part) in parts.enumerated() {
                if i > 0 { endLine() }
                line += part
            }
            if line.utf8.count > 4 * Self.longest { line = String(line.suffix(Self.longest)) }
        case .rewriteLine(let s):
            line = String(s.suffix(Self.longest))
        case .activity(let a):
            // An earlier step that's done by now isn't news.
            guard steps.insert(a.id).inserted || a.id == step else { return }
            guard let title = a.title.split(whereSeparator: \.isNewline).first else { return }
            step = a.id
            before = String(title)
            line = ""
        case .steered:
            endLine()
        default:
            break
        }
        // Written since, so the step is over as far as this goes.
        if !line.allSatisfy(\.isWhitespace) { step = nil }
    }

    private mutating func endLine() {
        if !MarkdownStyle.summary(String(line.suffix(500))).isEmpty {
            before = line
            step = nil
        }
        line = ""
    }
}
