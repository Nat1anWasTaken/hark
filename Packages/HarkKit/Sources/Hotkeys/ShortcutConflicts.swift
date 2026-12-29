public nonisolated enum ShortcutConflicts {
    private struct Entry {
        let index: Int
        let steps: [KeyStep]
        let hold: Bool
        let display: String
    }

    private enum Relation { case none, same, blocks, delays }

    /// Shortcuts that can't work together, and presses that will have to wait
    /// for a possible double press. Earlier shortcuts win. Shortcuts that
    /// can't be read are skipped.
    public static func find(in shortcuts: [Shortcut]) -> [ShortcutProblem] {
        var problems: [ShortcutProblem] = []
        var working: [Entry] = []
        for (i, shortcut) in shortcuts.enumerated() {
            guard let sequence = try? KeySequence(parsing: shortcut.keys) else { continue }
            let entry = Entry(index: i, steps: sequence.steps, hold: shortcut.hold == true, display: sequence.display)
            var delays: [ShortcutProblem] = []
            var conflict: ShortcutProblem?
            for other in working {
                let (short, long) = entry.steps.count < other.steps.count ? (entry, other) : (other, entry)
                let pair = [other.index, i]
                switch relation(short, long) {
                case .none: continue
                case .same:
                    conflict = ShortcutProblem(.conflict, pair, in: shortcuts, "「\(other.display)」和「\(entry.display)」是同樣的按法，只有前面那個有作用。")
                case .blocks:
                    conflict = ShortcutProblem(.conflict, pair, in: shortcuts, "「\(long.display)」一開始就會按到「\(short.display)」，兩個不能同時用。現在只有「\(other.display)」有作用。")
                case .delays:
                    delays.append(ShortcutProblem(.delayed, pair, in: shortcuts, "「\(short.display)」會晚一點點觸發，因為要先確定你不是要按「\(long.display)」。"))
                }
                if conflict != nil { break }
            }
            if let conflict {
                problems.append(conflict)
            } else {
                problems += delays
                working.append(entry)
            }
        }
        return problems
    }

    private static func relation(_ short: Entry, _ long: Entry) -> Relation {
        guard zip(short.steps, long.steps).allSatisfy({ $0.overlaps($1) }) else { return .none }
        let n = short.steps.count
        if n == long.steps.count { return short.hold == long.hold ? .same : .none }
        // A hold only starts if the key stays down, so it never gets in the way.
        if short.hold { return .none }
        return long.steps[n].overlaps(long.steps[n - 1]) ? .delays : .blocks
    }
}
