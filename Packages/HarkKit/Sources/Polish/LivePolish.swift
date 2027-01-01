import Foundation
import STTCore

/// Tidies up dictated text while more of it is still coming in. Every pass
/// gets all that was heard so far, as people correct what they said sentences
/// ago. Only one runs at a time; what it didn't see follows it as heard.
@MainActor public final class LivePolish {
    private let polish: @Sendable (String) async throws -> String
    private let onChange: () -> Void
    private var pieces: [String] = []
    private var polished = ""
    /// How many pieces `polished` stands for.
    private var covered = 0
    private var work: Task<Void, Never>?
    /// How many pieces `work` was given.
    private var given = 0
    private var isFinishing = false
    /// Why the last pass failed.
    public private(set) var problem: String?

    /// - Parameter onChange: the text changed by itself, not by `add`.
    public init(_ polish: @escaping @Sendable (String) async throws -> String, onChange: @escaping () -> Void) {
        self.polish = polish
        self.onChange = onChange
    }

    /// As it was said.
    public var heard: String { Self.join("", pieces[...]) }
    /// The best there is for now.
    public var text: String { Self.join(polished, pieces[covered...]) }

    private static func join(_ start: String, _ rest: ArraySlice<String>) -> String {
        rest.reduce(start) { $0.isEmpty ? $1 : Joiner.join($0, $1) }
    }

    public func add(_ piece: String) {
        pieces.append(piece)
        if work == nil { start() }
    }

    /// Wait until all of it was seen, but not for long: the text as heard is
    /// better than being kept from sending it.
    public func finish(patience: Duration? = nil) async {
        isFinishing = true
        guard covered < pieces.count else { return }
        if work == nil || given < pieces.count {
            work?.cancel()
            start()
        }
        guard let work else { return }
        let patience = patience ?? .seconds(3) + .milliseconds(5 * heard.count)
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: patience)
            if Task.isCancelled { return }
            self?.problem = "等太久了。"
            work.cancel()
        }
        await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        deadline.cancel()
        self.work = nil
    }

    /// Nothing changes any more.
    public func cancel() {
        isFinishing = true
        work?.cancel()
    }

    private func start() {
        let n = pieces.count, heard = heard
        given = n
        problem = nil
        work = Task { [weak self, polish] in
            let result: Result<String, any Error>
            do { result = .success(try await polish(heard)) } catch { result = .failure(error) }
            if Task.isCancelled { return }
            self?.done(n, result)
        }
    }

    private func done(_ n: Int, _ result: Result<String, any Error>) {
        work = nil
        switch result {
        case .success(let t):
            polished = t
            covered = n
            onChange()
            if !isFinishing, pieces.count > n { start() }
        // Tried again once there's more to go on, or at the end.
        case .failure(let e): problem = describe(e)
        }
    }
}
