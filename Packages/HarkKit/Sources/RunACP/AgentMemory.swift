import Foundation
import Launch
import RunCore

/// What's known about each profile's agent from the times it ran: its
/// commands, and the session a new prompt may go on with.
public struct AgentMemory: Sendable {
    /// How long a list of commands is used without asking again.
    static let freshness: TimeInterval = 24 * 60 * 60
    /// Sessions to go back to, for each profile.
    static let maxPast = 50

    /// A session to go back to.
    public struct Past: Codable, Sendable, Equatable {
        public var id: String
        /// What the agent calls it, or the prompt it began with, on one line.
        public var title: String
        public var date: Date

        public init(id: String, title: String, date: Date) { (self.id, self.title, self.date) = (id, title, date) }
    }

    private struct Entry: Codable {
        struct Commands: Codable { var list: [Command]; var date: Date }
        struct Session: Codable {
            var id: String
            var date: Date
            /// It was picked from the past ones, and nothing was sent since.
            var isPicked: Bool?
        }

        // A profile that runs something else, or elsewhere, has another agent.
        var run: String
        var cwd: String
        var shell: String?
        var commands: Commands?
        var session: Session?
        /// Newest first.
        var past: [Past]?

        init(_ profile: Profile) { (run, cwd, shell) = (profile.run, profile.cwd, profile.shell) }
        func isAbout(_ p: Profile) -> Bool { run == p.run && cwd == p.cwd && shell == p.shell }
    }

    private var entries: [String: Entry]
    /// The last reply in each session. Only the prompts are ever saved.
    private var replies: [String: String] = [:]
    private let url: URL

    public static var url: URL { .applicationSupportDirectory.appending(path: "Hark/agents.json") }

    public init(url: URL = url) {
        self.url = url
        entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: url))) ?? [:]
    }

    private func entry(_ id: String, _ profile: Profile) -> Entry? { entries[id].flatMap { $0.isAbout(profile) ? $0 : nil } }

    // MARK: Commands

    /// Nil if they were never listed.
    public func commands(of id: String, _ profile: Profile) -> [Command]? { entry(id, profile)?.commands?.list }

    public func needsCommands(of id: String, _ profile: Profile, now: Date = .now) -> Bool {
        guard let date = entry(id, profile)?.commands?.date else { return true }
        return abs(now.timeIntervalSince(date)) > Self.freshness
    }

    // MARK: Sessions

    /// The session to go on with, if the last message isn't too long ago.
    public func session(of id: String, _ profile: Profile, now: Date = .now) -> String? { current(of: id, profile, now: now)?.id }

    /// The same, with the time of that message.
    public func current(of id: String, _ profile: Profile, now: Date = .now) -> (id: String, date: Date)? {
        guard let last = entry(id, profile)?.session, Self.goesOn(since: last.date, profile, now: now) else { return nil }
        return (last.id, last.date)
    }

    /// Whether a conversation still goes on when its last message was then.
    public static func goesOn(since date: Date, _ profile: Profile, now: Date = .now) -> Bool {
        guard let timeout = profile.sessionTimeout, timeout > 0 else { return false }
        // A date in the future means the clock was changed.
        let age = now.timeIntervalSince(date)
        return age >= -60 && age < TimeInterval(timeout) * 60
    }

    /// - Parameter session: only if it's this one, or any if nil.
    public mutating func forgetSession(of id: String, _ session: String? = nil) {
        guard let last = entries[id]?.session, session == nil || last.id == session else { return }
        entries[id]?.session = nil
        save()
    }

    /// The latest conversation, and whether a prompt would go on with it.
    /// Its title is empty if that was forgotten.
    public func last(of id: String, _ profile: Profile, now: Date = .now) -> (past: Past, goesOn: Bool)? {
        guard let current = session(of: id, profile, now: now), let entry = entry(id, profile) else {
            return past(of: id, profile, now: now).first.map { ($0, false) }
        }
        let known = entry.past?.first { $0.id == current }
        return (known ?? Past(id: current, title: "", date: entry.session?.date ?? now), true)
    }

    // MARK: Past sessions

    /// Those that can be gone back to, newest first, without the one a prompt
    /// would go on with anyway.
    /// - Parameter open: leave these out instead, as they're in use.
    public func past(of id: String, _ profile: Profile, except open: Set<String>? = nil, now: Date = .now) -> [Past] {
        guard profile.sessionTimeout ?? 0 > 0 else { return [] }
        let open = open ?? Set([session(of: id, profile, now: now)].compactMap(\.self))
        return (entry(id, profile)?.past ?? []).filter { !open.contains($0.id) }
    }

    /// What's known about a session, if it wasn't forgotten.
    public func past(_ session: String, of id: String, _ profile: Profile) -> Past? {
        entry(id, profile)?.past?.first { $0.id == session }
    }

    /// Go on with that session from now, however old it is.
    /// - Returns: the session and its last reply, if that's still known.
    public mutating func goBack(
        to session: String, of id: String, _ profile: Profile, except open: Set<String>? = nil, now: Date = .now
    ) -> (past: Past, reply: String?)? {
        guard let past = past(of: id, profile, except: open, now: now).first(where: { $0.id == session }) else { return nil }
        entries[id]?.session = .init(id: session, date: now, isPicked: true)
        save()
        return (past, replies[session])
    }

    /// Whether the session to go on with was picked, so that no other will do.
    public func isPicked(_ id: String, _ profile: Profile) -> Bool { entry(id, profile)?.session?.isPicked ?? false }

    /// Their titles are prompts, so they go when those do.
    public mutating func forgetPast() {
        for id in entries.keys { entries[id]?.past = nil }
        replies = [:]
        save()
    }

    // MARK: Taking note

    /// - Parameter prompt: what was sent; a new session is known by it.
    public mutating func add(_ note: AgentNote, about id: String, _ profile: Profile, prompt: String = "", now: Date = .now) {
        var entry = entry(id, profile) ?? Entry(profile)
        switch note {
        case .commands(let list): entry.commands = .init(list: list, date: now)
        case .session(let session):
            guard profile.sessionTimeout ?? 0 > 0 else { return }
            entry.session = .init(id: session, date: now)
            let title = Self.line(prompt)
            var past = entry.past ?? []
            let known = past.firstIndex { $0.id == session }.map { past.remove(at: $0) }
            if known != nil || !title.isEmpty { past.insert(Past(id: session, title: known?.title ?? title, date: now), at: 0) }
            past.dropFirst(Self.maxPast).forEach { replies[$0.id] = nil }
            entry.past = Array(past.prefix(Self.maxPast))
        case .reply(let text, let session):
            if entry.past?.contains(where: { $0.id == session }) == true { replies[session] = text.isEmpty ? nil : text }
            return
        case .title(let title, let session):
            // Without one it keeps the last, which still says what it's about.
            guard let i = entry.past?.firstIndex(where: { $0.id == session }), let title = title.map(Self.line), !title.isEmpty,
                  entry.past?[i].title != title else { return }
            entry.past?[i].title = title
        case .lost(let session):
            // It stays among the past ones: the reason may be a passing one.
            guard entry.session?.id == session else { return }
            entry.session = nil
        }
        entries[id] = entry
        save()
    }

    private static func line(_ s: String) -> String {
        String(s.prefix(600).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }

    /// If it can't be saved, it still lasts until Hark quits.
    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}
