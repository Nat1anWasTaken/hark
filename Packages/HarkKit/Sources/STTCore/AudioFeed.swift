import Foundation

/// Mono 16-bit audio on its way to a provider, in chunks of about 50 ms.
/// Holds what comes in before the connection is up, and outlives a
/// connection, so nothing said meanwhile is lost.
public final class AudioFeed: Sendable {
    private struct State {
        var chunks: ArraySlice<[Int16]> = []
        var finished = false
        var waiting: (id: Int, continuation: CheckedContinuation<[Int16]?, Never>)?
        var ids = 0
        var cancelled = -1
        var watching: [Int: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Locked(State())

    public init() {}

    public func push(_ chunk: [Int16]) {
        let waiting: CheckedContinuation<[Int16]?, Never>? = state.with {
            guard !$0.finished else { return nil }
            if let w = $0.waiting { $0.waiting = nil; return w.continuation }
            $0.chunks.append(chunk)
            return nil
        }
        waiting?.resume(returning: chunk)
    }

    /// No more audio is coming; what's held can still be read.
    public func finish() {
        let (waiting, watching) = state.with {
            $0.finished = true
            defer { $0.waiting = nil; $0.watching = [:] }
            return ($0.waiting?.continuation, $0.watching.values)
        }
        waiting?.resume(returning: nil)
        watching.forEach { $0.resume() }
    }

    /// Return a chunk that couldn't be sent, to be read again first.
    func putBack(_ chunk: [Int16]) { state.with { $0.chunks = [chunk] + $0.chunks } }

    /// Wait until no more audio is coming, or the task is cancelled.
    func untilFinished() async {
        let id = state.with { $0.ids += 1; return $0.ids }
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                let now = state.with {
                    if $0.finished || Task.isCancelled { return true }
                    $0.watching[id] = c
                    return false
                }
                if now { c.resume() }
            }
        } onCancel: {
            state.with { $0.watching.removeValue(forKey: id) }?.resume()
        }
    }

    /// True once everything has been read and no more will come.
    public var isFinished: Bool { state.with { $0.finished && $0.chunks.isEmpty } }

    /// The next chunk, or nil at the end or when the task is cancelled. Only
    /// one reader at a time.
    public func next() async -> [Int16]? {
        let id = state.with { $0.ids += 1; return $0.ids }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                let ready: [Int16]?? = state.with {
                    if $0.cancelled == id { return .some(nil) }
                    if let chunk = $0.chunks.popFirst() { return .some(chunk) }
                    if $0.finished { return .some(nil) }
                    $0.waiting = (id, c)
                    return nil
                }
                if let ready { c.resume(returning: ready) }
            }
        } onCancel: {
            let waiting: CheckedContinuation<[Int16]?, Never>? = state.with {
                $0.cancelled = id
                guard $0.waiting?.id == id else { return nil }
                defer { $0.waiting = nil }
                return $0.waiting?.continuation
            }
            waiting?.resume(returning: nil)
        }
    }

    /// Little-endian bytes, as every service wants them.
    public static func bytes(_ samples: [Int16]) -> Data { samples.withUnsafeBytes { Data($0) } }
}
