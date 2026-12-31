import RunCore

/// What an agent repeats of a session while loading it. Unlike a reply it's
/// known in full before any of it is shown, so of a long one the end is kept.
struct Replay {
    private var all: [RunEvent] = []
    private var steps: [String: Int] = [:]
    private var lastMessage: String?

    /// - Parameter message: the id of the message this is a piece of, if known.
    mutating func hear(_ text: String, _ message: String?) {
        guard !text.isEmpty else { return }
        if case .steered(let before)? = all.last {
            all[all.count - 1] = .steered(before + separator(message) + text)
        } else {
            all.append(.steered(text))
        }
        lastMessage = message
    }

    mutating func reply(_ text: String, _ message: String?) {
        guard !text.isEmpty else { return }
        if case .text(let before)? = all.last {
            all[all.count - 1] = .text(before + separator(message) + text)
        } else {
            all.append(.text(text))
        }
        lastMessage = message
    }

    mutating func step(_ activity: Activity) {
        if let i = steps[activity.id] {
            all[i] = .activity(activity)
        } else {
            steps[activity.id] = all.count
            all.append(.activity(activity))
        }
    }

    private func separator(_ message: String?) -> String { message != nil && message != lastMessage ? "\n\n" : "" }

    /// The latest part of it that fits, from the start of a turn if possible.
    func events(bytes: Int = Conversation.limit, count: Int = Conversation.maxSteps) -> [RunEvent] {
        var left = bytes, kept: [RunEvent] = []
        for event in all.reversed() {
            guard kept.count < count else { break }
            if case .text(let s) = event, kept.isEmpty, s.utf8.count > left {
                kept = [.text(String(decoding: s.utf8.suffix(left), as: UTF8.self).trimmingPrefix { $0 == "\u{FFFD}" }.description)]
                break
            }
            left -= Self.size(event)
            guard left >= 0 else { break }
            kept.append(event)
        }
        kept.reverse()
        let isCut = kept.count < all.count || kept.first != all.first
        guard isCut else { return kept }
        if let turn = kept.firstIndex(where: { if case .steered = $0 { true } else { false } }) { kept.removeFirst(turn) }
        return [.text("（較早的內容沒有顯示。）\n\n")] + kept
    }

    private static func size(_ event: RunEvent) -> Int {
        switch event {
        case .text(let s), .steered(let s): s.utf8.count
        default: 0
        }
    }
}
