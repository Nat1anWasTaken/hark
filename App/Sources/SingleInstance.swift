import AppKit

/// Keeps a second copy of Hark from running, wherever it was opened from.
/// Two would fight over the same shortcuts and settings.
enum SingleInstance {
    /// Whether this copy may run. If not, the one that already is has been
    /// asked to show itself.
    ///
    /// A lock decides, not the list of running apps: two copies opened at the
    /// same moment would both find the other there. The system lets go of the
    /// lock however Hark ends.
    static func claim() -> Bool {
        let id = Bundle.main.bundleIdentifier ?? "tw.nath.hark"
        let folder = URL.applicationSupportDirectory.appending(path: id, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Left open on purpose, for as long as this copy runs.
        let lock = open(folder.appending(path: "lock").path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        // Running twice is better than not at all.
        guard lock >= 0 else { return true }
        if take(lock) { return true }
        #if DEBUG
        // A build just made is the one to try out.
        others(id).forEach { $0.terminate() }
        if wait(5, until: { take(lock) }) { return true }
        #endif
        showOther(id)
        return false
    }

    /// False only when another copy has it.
    private static func take(_ lock: Int32) -> Bool {
        flock(lock, LOCK_EX | LOCK_NB) == 0 || errno != EWOULDBLOCK
    }

    private static func others(_ id: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0 != .current }
    }

    /// Arrives there as `applicationShouldHandleReopen`.
    private static func showOther(_ id: String) {
        guard let url = others(id).first?.bundleURL else { return }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        var isDone = false
        Task {
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: options)
            isDone = true
        }
        wait(3) { isDone }
    }

    @discardableResult
    private static func wait(_ seconds: TimeInterval, until isDone: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !isDone() {
            guard Date() < end else { return false }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        return true
    }
}
