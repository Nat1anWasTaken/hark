import AppKit
import RunCore

/// One conversation: what runs in it, what it said, and what's being written
/// to it. The bar shows one of them at a time.
final class Tab {
    enum Phase { case idle, running, done }

    private static var count = 0
    /// Never used again, not even after the tab is gone.
    let id: Int
    /// Who a prompt from here goes to. Only the app knows what it means.
    var owner: String?
    /// Kept for as long as the tab is, so that going back to it lays nothing
    /// out again and finds it scrolled to the same place.
    let transcript: TranscriptView

    var phase = Phase.idle
    var session: (any RunSession)?
    /// Tells a run's events from those of one that was given up.
    var run = 0
    var questions: [PermissionRequest] = []
    /// What the ball says while the agent works.
    var work = LatestWork()
    var sent = ""
    /// The last run failed or was stopped, so its prompt is still wanted.
    var keepsPrompt = false
    var isStopping = false
    /// The agent takes what it's told while it works.
    var isSteerable = false
    /// What it was told during this run, and whether it took it.
    var steers: [(text: String, isTaken: Bool)] = []
    /// The last one on its way, so that they arrive in order.
    var steering: Task<Void, Never>?
    /// Texts that didn't get anywhere, to put back into the prompt as soon as
    /// that doesn't get in the way of writing.
    var returned: [String] = []
    var notice: (message: String, isError: Bool)?
    /// Only a profile being tried out: nothing goes on from it.
    var isTrial = false

    /// The prompt the conversation began with, on one line.
    var title: String?
    /// The title before this run, in case nothing comes of it.
    var earlierTitle: String?
    /// The prompt while another tab is on show.
    var draft = ""
    var selection = NSRange()
    /// When it was last on show, as a count.
    var used = 0
    /// It ended while nobody was looking.
    var unseen = false
    var hasFailed = false
    /// What the last reply comes down to, worked out once it's over.
    var summary = ""
    var ended = Date.distantPast
    /// ⌘W was pressed while it's at work.
    var closeAsked: Date?

    init(_ owner: String?, transcript: TranscriptView = TranscriptView()) {
        Self.count += 1
        id = Self.count
        self.owner = owner
        self.transcript = transcript
    }

    var canSteer: Bool { phase == .running && isSteerable && !isStopping }
    var isWorking: Bool { phase == .running && !isStopping }

    var state: TabState {
        if !questions.isEmpty { return .waiting }
        if phase == .running { return .working }
        if unseen { return hasFailed ? .failed : .done }
        return .idle
    }

    /// Nothing in it that anyone would miss, apart from what's in the prompt
    /// while it's on show.
    var isBlank: Bool {
        phase == .idle && returned.isEmpty && notice == nil && draft.allSatisfy(\.isWhitespace)
    }

    var name: String { title ?? "新對話" }

    static func title(of prompt: String) -> String? {
        let line = prompt.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(120)
        return line.isEmpty ? nil : String(line)
    }
}

enum TabState { case idle, working, waiting, done, failed

    /// Said by VoiceOver after the title.
    var name: String {
        switch self {
        case .idle: ""
        case .working: "進行中"
        case .waiting: "需要你的同意"
        case .done: "完成"
        case .failed: "失敗"
        }
    }
}
