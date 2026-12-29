import Foundation

/// A timer that fires once. Strict, because App Nap would stretch a quarter
/// of a second in an app without windows.
final class OneShot {
    private var source: (any DispatchSourceTimer)?

    func set(at time: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        cancel()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now() + max(0, time - Self.now), leeway: .milliseconds(2))
        timer.setEventHandler { MainActor.assumeIsolated(action) }
        timer.activate()
        source = timer
    }

    func cancel() {
        source?.cancel()
        source = nil
    }

    /// On the same clock as the times of events.
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
