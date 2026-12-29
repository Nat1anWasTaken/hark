/// What a tool call would do, put together from everything the agent said
/// about it. Whoever approves one must be able to see all of it.
struct Consequences {
    private static let limit = 40_000

    private var input: Value?
    private var paths: [String] = []
    private var diffs: [ToolCall.Diff] = []

    /// Take over what a message mentions and keep the rest.
    mutating func note(_ call: ToolCall) {
        if let new = call.input { input = new }
        if let new = call.paths { paths = new }
        if let new = call.diffs, !new.isEmpty { diffs = new }
    }

    /// Longer titles don't fit in the bar. They're often a whole command.
    static func fits(_ title: String) -> Bool { title.count <= 40 && !title.contains(where: \.isNewline) }

    /// Nil when the title says it all by itself.
    func detail(title: String, directory: String) -> String? {
        var parts: [String] = []
        let titleFits = Self.fits(title)
        if !titleFits { parts.append(title) }

        var fields: [String: Value] = [:]
        if case .object(let o)? = input { fields = o }
        let command: String? = switch fields.removeValue(forKey: "command") {
        // Agents disagree on whether a command is one string or its words.
        case .list(let words)?: words.map(\.text).joined(separator: " ")
        case let value?: value.text
        case nil: nil
        }
        if let command { parts.append(command) }
        for key in ["cwd", "workdir"] {
            if case .string(directory)? = fields[key] { fields[key] = nil }
        }
        // A diff already shows what the input of an edit says.
        if diffs.isEmpty {
            parts += fields.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.text)" }
            if case .object? = input {} else if let input { parts.append(input.text) }
        }
        parts += diffs.map(Self.text)
        // That a command runs in the working directory goes without saying.
        parts += paths.filter { p in !(command != nil && p == directory) && !diffs.contains { $0.path == p } }

        var seen = Set<String>()
        parts = parts.filter { part in
            guard !part.isEmpty, seen.insert(part).inserted else { return false }
            return !(titleFits && title.contains(part))
        }
        guard !parts.isEmpty else { return nil }
        let text = parts.joined(separator: "\n")
        guard text.count > Self.limit else { return text }
        return text.prefix(Self.limit) + "\n\n（內容太長，後面還有 \(text.count - Self.limit) 個字沒有顯示。）"
    }

    /// The lines that change, without the same ones around them.
    private static func text(_ diff: ToolCall.Diff) -> String {
        var old = (diff.oldText ?? "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        var new = diff.newText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        if diff.oldText == nil { old = [] }
        while let a = old.first, let b = new.first, a == b { old.removeFirst(); new.removeFirst() }
        while let a = old.last, let b = new.last, a == b { old.removeLast(); new.removeLast() }
        return ([diff.path] + old.map { "- \($0)" } + new.map { "+ \($0)" }).joined(separator: "\n")
    }
}
