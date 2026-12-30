import Foundation
import RunCore

/// The command at the very start of a prompt, while the caret is in it.
struct CommandToken: Equatable {
    /// With the slash.
    var range: NSRange
    /// From the slash up to the caret; what's after it isn't searched for.
    var query: String
    /// All of it, without the slash.
    var name: String

    init?(in text: String, caret: NSRange) {
        let s = text as NSString
        guard caret.length == 0 else { return nil }
        var start = 0
        while start < s.length, Self.isSpace(s.character(at: start)) { start += 1 }
        guard start < s.length, s.character(at: start) == 0x2F, caret.location > start else { return nil }
        var end = start + 1
        while end < s.length, !Self.isSpace(s.character(at: end)) { end += 1 }
        guard caret.location <= end else { return nil }
        range = NSRange(location: start, length: end - start)
        query = s.substring(with: NSRange(location: start + 1, length: caret.location - start - 1))
        name = s.substring(with: NSRange(location: start + 1, length: end - start - 1))
    }

    private static func isSpace(_ c: unichar) -> Bool {
        Unicode.Scalar(c).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
    }

    /// The command that was typed and is still waiting for what comes after it.
    static func awaitingInput(in text: String) -> String? {
        guard text.hasPrefix("/"), text.hasSuffix(" ") else { return nil }
        let name = text.dropFirst().dropLast()
        return name.isEmpty || name.contains(where: \.isWhitespace) ? nil : String(name)
    }
}

/// What's typed after a command's name, while the caret is in it.
struct CommandArgument: Equatable {
    var name: String
    var query: String

    init?(in text: String, caret: NSRange) {
        // The caret has to be past the name, and past the space after it.
        let slash = (text as NSString).range(of: "/")
        guard caret.length == 0, slash.location != NSNotFound,
              let token = CommandToken(in: text, caret: NSRange(location: NSMaxRange(slash), length: 0)),
              !token.name.isEmpty, caret.location > NSMaxRange(token.range) else { return nil }
        name = token.name
        query = (text as NSString).substring(from: NSMaxRange(token.range)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct CommandMatch: Equatable {
    var command: Command
    /// Which characters of the name were typed.
    var typed: IndexSet = []
    /// It's not a command but a choice for one: the name is only its id.
    var isChoice = false

    /// The choices with every word in them, in the order given.
    static func find(_ query: String, in choices: [Command.Choice]) -> [CommandMatch] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return choices.filter { c in words.allSatisfy { c.title.localizedCaseInsensitiveContains($0) } }
            .map { CommandMatch(command: Command(name: $0.id, description: $0.title, origin: $0.detail), isChoice: true) }
    }

    /// The commands that fit, best first and otherwise in the order given.
    /// Descriptions only count when no name fits: they say all sorts of things.
    static func find(_ query: String, in commands: [Command]) -> [CommandMatch] {
        guard !query.isEmpty else { return commands.map { CommandMatch(command: $0) } }
        let q = query.map { $0.lowercased() }
        let found = commands.enumerated().compactMap { i, command in
            rank(q, command).map { (rank: $0.0, index: i, match: CommandMatch(command: command, typed: $0.1)) }
        }
        .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
        .map(\.match)
        guard found.isEmpty, q.count > 1 else { return found }
        return commands.filter { $0.description.localizedCaseInsensitiveContains(query) }.map { CommandMatch(command: $0) }
    }

    private static func rank(_ q: [String], _ command: Command) -> (Int, IndexSet)? {
        let name = command.name.map { $0.lowercased() }
        func startsWord(_ i: Int) -> Bool { i == 0 || !name[i - 1].allSatisfy { $0.isLetter || $0.isNumber } }
        if q.count <= name.count {
            let places = (0...(name.count - q.count)).filter { name[$0..<($0 + q.count)].elementsEqual(q) }
            if places.first == 0 { return (q.count == name.count ? 0 : 1, IndexSet(0..<q.count)) }
            if let i = places.first(where: startsWord) ?? places.first {
                return (startsWord(i) ? 2 : 3, IndexSet(i..<(i + q.count)))
            }
            // Letters in order, starting at some word, as in `pcc`.
            for start in name.indices where name[start] == q[0] && startsWord(start) {
                var found = IndexSet(), next = 0
                for i in start..<name.count where next < q.count && name[i] == q[next] {
                    found.insert(i)
                    next += 1
                }
                if next == q.count { return (4, found) }
            }
        }
        return nil
    }
}
