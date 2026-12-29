/// Which shortcuts can be used, and what is wrong with the others.
nonisolated struct ShortcutPlan {
    private(set) var usable: [(index: Int, sequence: KeySequence)] = []
    private(set) var problems: [ShortcutProblem] = []

    init(_ shortcuts: [Shortcut], canListen: Bool, hasKey: (Key) -> Bool) {
        let conflicts = ShortcutConflicts.find(in: shortcuts)
        let leftOut = Set(conflicts.filter { $0.kind == .conflict }.compactMap(\.indices.last))
        var blocked: [(index: Int, sequence: KeySequence)] = []
        for (i, shortcut) in shortcuts.enumerated() where !leftOut.contains(i) {
            do {
                let sequence = try KeySequence(parsing: shortcut.keys)
                if let key = sequence.steps.compactMap(\.key).first(where: { !hasKey($0) }) {
                    problems.append(ShortcutProblem(.registrationFailed, [i], in: shortcuts, "現在的鍵盤配置沒有「\(key.symbol)」這個按鍵，所以「\(sequence.display)」不能用。"))
                } else if sequence.needsInputMonitoring, !canListen {
                    blocked.append((i, sequence))
                } else {
                    usable.append((i, sequence))
                }
            } catch {
                problems.append(ShortcutProblem(.unparsable, [i], in: shortcuts, error.localizedDescription))
            }
        }
        problems += conflicts
        if !blocked.isEmpty {
            let names = blocked.map { "「\($0.sequence.display)」" }.joined(separator: "、")
            problems.append(ShortcutProblem(.needsInputMonitoring, blocked.map(\.index), in: shortcuts, "要用\(names)，請到「系統設定 > 隱私權與安全性 > 輸入監控」允許 Hark。"))
        }
    }
}
