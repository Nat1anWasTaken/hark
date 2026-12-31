import Foundation

/// Turns presses and releases into triggers. It never looks at a clock or a
/// keyboard: every call says when it happened, and `deadline` says when to
/// call `advance` next.
nonisolated struct GestureMachine {
    struct Entry {
        var steps: [KeyStep]
        var hold = false
    }

    struct Timing {
        /// Between presses of the same keys.
        var multiTap: TimeInterval = 0.25
        /// Longer than this is a hold, and no longer a tap if the same keys
        /// are also held or part of a sequence.
        var hold: TimeInterval = 0.25
        /// Between different steps.
        var step: TimeInterval = 1
    }

    struct Moment {
        var time: TimeInterval
        /// Counts key presses and clicks anywhere, so ⌘C isn't a tap of ⌘.
        var activity: UInt32 = 0
    }

    struct Trigger: Equatable {
        var entry: Int
        var phase: ShortcutCenter.Phase
    }

    private enum Press {
        case hotKey(HotKey, held: Set<Modifier>)
        case modifiers(Set<Modifier>)
    }

    /// From the first modifier going down until none is.
    private struct Gesture {
        var peak: Set<Modifier>
        let began: TimeInterval
        /// When the last modifier joined.
        var grew: TimeInterval
        let activity: UInt32
        /// Used for something else.
        var spoiled = false
        /// Down for long enough to tell whether it is a hold.
        var judged = false
    }

    let entries: [Entry]
    var timing: Timing

    /// How many steps are done, and the entries that could still go on.
    private var depth = 0
    private var waiting: [Int]
    private var lastStep = Moment(time: 0)
    private var lastWasTap = false
    /// Done, but held back in case the same keys are pressed again.
    private var late: [Int] = []

    private var down: Set<HotKey> = []
    private var gesture: Gesture?
    private var held: Set<Modifier> = []
    /// Will be holds if the key is still down at the deadline.
    private var holding: (key: HotKey, entries: [Int], deadline: TimeInterval)?
    private var active: [(entry: Int, press: Press)] = []

    init(_ entries: [Entry], timing: Timing = Timing()) {
        self.entries = entries
        self.timing = timing
        waiting = Array(entries.indices)
    }

    // MARK: What the outside has to do

    /// The hot keys to watch for right now.
    var armed: Set<HotKey> {
        // A key that is down stays until released, or its repeats would be
        // typed into the app in front.
        var keys = down
        keys.formUnion(entries.compactMap { $0.steps[0].hotKey })
        if depth > 0 { keys.formUnion(waiting.compactMap { entries[$0].steps[depth].hotKey }) }
        return keys
    }

    /// When to call `advance`. Nil while nothing is undecided.
    var deadline: TimeInterval? {
        var times: [TimeInterval] = []
        if let g = gesture, !g.spoiled, !g.judged, !holds(of: g.peak).entries.isEmpty { times.append(g.grew + timing.hold) }
        if let holding { times.append(holding.deadline) }
        // Other waits change nothing when they end, so they don't need a
        // timer: the next event finds them expired.
        if depth > 0 {
            times += waiting.filter { !late.isEmpty || entries[$0].steps[depth].hotKey != nil }.map(expiry)
        }
        return times.min()
    }

    /// The entries that modifiers being down now may turn out to be, if
    /// nothing else is pressed first.
    func promised(at now: Moment) -> [Int] {
        guard let g = gesture, !g.spoiled, g.activity == now.activity,
              now.time - g.began < timing.hold || !mustBeQuick(g.peak) else { return [] }
        func find(_ list: some Sequence<Int>, at depth: Int) -> [Int] {
            list.filter { entries[$0].steps.count == depth + 1 && entries[$0].steps[depth].matches(modifiers: g.peak) }
        }
        let next = find(waiting, at: depth)
        return next.isEmpty ? find(entries.indices, at: 0) : next
    }

    // MARK: What happened

    mutating func pressed(_ hotKey: HotKey, held: Set<Modifier> = [], at now: Moment) -> [Trigger] {
        var out = advance(to: now)
        // Hot keys don't repeat, so the release must have gone missing.
        if down.contains(hotKey) { out += release(hotKey) }
        down.insert(hotKey)
        gesture?.spoiled = true
        return out + take(.hotKey(hotKey, held: held), at: now)
    }

    mutating func released(_ hotKey: HotKey, at now: Moment) -> [Trigger] {
        let out = advance(to: now)
        return out + release(hotKey)
    }

    mutating func modifiers(_ new: Set<Modifier>, at now: Moment) -> [Trigger] {
        var out = advance(to: now)
        let old = held
        held = new
        out += end { if case .modifiers(let needed) = $0 { !needed.isSubset(of: new) } else { false } }

        if old.isEmpty, !new.isEmpty {
            // Something was typed since the last tap.
            if depth > 0, lastWasTap, lastStep.activity != now.activity { out += startOver() }
            gesture = Gesture(peak: new, began: now.time, grew: now.time, activity: now.activity)
        } else if !new.isSubset(of: old) {
            gesture?.peak.formUnion(new)
            gesture?.grew = now.time
            gesture?.judged = false
        } else if new.isEmpty, let g = gesture {
            gesture = nil
            if !g.spoiled, g.activity == now.activity, now.time - g.began < timing.hold || !mustBeQuick(g.peak) {
                out += take(.modifiers(g.peak), at: now)
            }
        } else if new != old {
            // Letting go of one of several doesn't begin a hold of the rest.
            gesture?.judged = true
        }
        return out
    }

    /// Another key was pressed that the activity count doesn't include.
    mutating func spoil() { gesture?.spoiled = true }

    mutating func advance(to now: Moment) -> [Trigger] {
        var out: [Trigger] = []
        if let g = gesture, !g.spoiled, !g.judged, now.time >= g.grew + timing.hold {
            gesture?.judged = true
            let found = holds(of: g.peak)
            if g.activity == now.activity, !found.entries.isEmpty {
                gesture?.spoiled = true
                // The press held back was the beginning of this one.
                if found.isNextStep { late = [] }
                out += begin(found.entries, .modifiers(g.peak))
            }
        }
        if let h = holding, now.time >= h.deadline {
            holding = nil
            out += begin(h.entries, .hotKey(h.key, held: []))
        }
        if depth > 0 {
            waiting = waiting.filter { expiry($0) > now.time }
            if !waiting.contains(where: repeats) { out += flush() }
            if waiting.isEmpty { out += startOver() }
        }
        return out
    }

    /// Forgets everything half done. Holds end, so nobody keeps listening.
    mutating func reset() -> [Trigger] {
        let ended = end { _ in true }
        self = GestureMachine(entries, timing: timing)
        return ended
    }

    // MARK: Steps

    private mutating func take(_ press: Press, at now: Moment) -> [Trigger] {
        var out: [Trigger] = []
        holding = nil
        var next = matches(press)
        if next.isEmpty, depth > 0 {
            out += startOver()
            next = matches(press)
        }
        guard !next.isEmpty else { return out }

        // Whatever was held back turned out to be the beginning of this.
        late = []
        depth += 1
        lastStep = now
        if case .modifiers = press { lastWasTap = true } else { lastWasTap = false }
        let done = next.filter { entries[$0].steps.count == depth }
        waiting = next.filter { entries[$0].steps.count > depth }

        let presses = done.filter { !entries[$0].hold }
        if waiting.contains(where: repeats) {
            late = presses
        } else {
            out += presses.map { Trigger(entry: $0, phase: .pressed) }
        }
        let holds = done.filter { entries[$0].hold }
        if case .hotKey(let key, _) = press, !holds.isEmpty {
            holding = (key, holds, now.time + timing.hold)
        }
        if waiting.isEmpty { out += startOver() }
        return out
    }

    private func matches(_ press: Press) -> [Int] {
        waiting.filter {
            let step = entries[$0].steps[depth]
            return switch press {
            case .hotKey(let key, let held): step.matches(key, held: held)
            case .modifiers(let held): step.matches(modifiers: held)
            }
        }
    }

    /// Entries that begin once these modifiers have been down long enough,
    /// as the next step of what is going on or else from the start.
    private func holds(of held: Set<Modifier>) -> (entries: [Int], isNextStep: Bool) {
        func find(_ list: some Sequence<Int>, at depth: Int) -> [Int] {
            list.filter {
                let entry = entries[$0]
                return entry.hold && entry.steps.count == depth + 1 && entry.steps[depth].matches(modifiers: held)
            }
        }
        let next = find(waiting, at: depth)
        return next.isEmpty ? (find(entries.indices, at: 0), false) : (next, true)
    }

    /// A slow tap of these could be mistaken for something else.
    private func mustBeQuick(_ held: Set<Modifier>) -> Bool {
        entries.contains { entry in
            (entry.hold || entry.steps.count > 1) && entry.steps.contains { $0.matches(modifiers: held) }
        }
    }

    /// The next step repeats the one just done.
    private func repeats(_ i: Int) -> Bool { entries[i].steps[depth].overlaps(entries[i].steps[depth - 1]) }

    private func expiry(_ i: Int) -> TimeInterval {
        let limit = lastStep.time + (repeats(i) ? timing.multiTap : timing.step)
        // Modifiers that went down in time get to finish.
        if let g = gesture, !g.spoiled, !g.judged, g.began < limit, entries[i].steps[depth].covers(g.peak) {
            return g.grew + timing.hold
        }
        return limit
    }

    private mutating func begin(_ holds: [Int], _ press: Press) -> [Trigger] {
        let out = startOver()
        active += holds.map { ($0, press) }
        return out + holds.map { Trigger(entry: $0, phase: .holdBegan) }
    }

    private mutating func release(_ hotKey: HotKey) -> [Trigger] {
        down.remove(hotKey)
        if holding?.key == hotKey { holding = nil }
        return end { if case .hotKey(hotKey, _) = $0 { true } else { false } }
    }

    private mutating func end(_ isOver: (Press) -> Bool) -> [Trigger] {
        let over = active.filter { isOver($0.press) }
        active.removeAll { isOver($0.press) }
        return over.map { Trigger(entry: $0.entry, phase: .holdEnded) }
    }

    private mutating func flush() -> [Trigger] {
        defer { late = [] }
        return late.map { Trigger(entry: $0, phase: .pressed) }
    }

    private mutating func startOver() -> [Trigger] {
        depth = 0
        waiting = Array(entries.indices)
        return flush()
    }
}
