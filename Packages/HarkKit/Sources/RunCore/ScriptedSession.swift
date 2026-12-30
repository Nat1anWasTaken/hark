/// Plays back a fixed list of events. Used by tests and the demo build.
public actor ScriptedSession: RunSession {
    public enum Step: Sendable {
        case emit(RunEvent)
        case wait(Duration)
        /// Emit a permission request and hold until it is answered.
        case ask(PermissionRequest)
    }

    public nonisolated let events: AsyncStream<RunEvent>
    private let continuation: AsyncStream<RunEvent>.Continuation
    private var player: Task<Void, Never>?
    private var pending: [PermissionRequest.ID: CheckedContinuation<Void, Never>] = [:]
    public private(set) var answers: [PermissionRequest.ID: PermissionOption.ID] = [:]

    private let takesSteers: Bool

    public init(_ steps: [Step], takesSteers: Bool = true) {
        self.takesSteers = takesSteers
        (events, continuation) = AsyncStream.makeStream()
        Task { await self.start(steps) }
    }

    private func start(_ steps: [Step]) {
        player = Task {
            for step in steps {
                if Task.isCancelled { break }
                switch step {
                case .emit(let event):
                    continuation.yield(event)
                case .wait(let duration):
                    try? await Task.sleep(for: duration)
                case .ask(let request):
                    await withCheckedContinuation { c in
                        pending[request.id] = c
                        continuation.yield(.permission(request))
                    }
                }
            }
            if Task.isCancelled { continuation.yield(.finished) }
            continuation.finish()
        }
    }

    public func respond(to request: PermissionRequest.ID, with option: PermissionOption.ID) {
        guard let waiting = pending.removeValue(forKey: request) else { return }
        answers[request] = option
        waiting.resume()
    }

    public func steer(_ text: String) {
        continuation.yield(takesSteers ? .steered(text) : .steerRefused(text, "refused"))
    }

    public func cancel() {
        player?.cancel()
        for (id, waiting) in pending {
            continuation.yield(.permissionWithdrawn(id))
            waiting.resume()
        }
        pending.removeAll()
    }
}
