import BarUI
import UserNotifications

/// Tells you about a run while the bar is hidden. Clicking brings it back.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let open: () -> Void
    private var center: UNUserNotificationCenter { .current() }

    init(open: @escaping () -> Void) {
        self.open = open
        super.init()
        center.delegate = self
    }

    func post(_ event: BarController.HiddenEvent) {
        let c = UNMutableNotificationContent()
        switch event {
        case .finished(let prompt, let reply):
            c.title = Self.line(prompt)
            c.body = Self.line(reply)
        case .failed(let prompt, let message):
            c.title = "失敗：\(Self.line(prompt))"
            c.body = message
        case .permission(let prompt, let title):
            c.title = "需要你的同意：\(Self.line(prompt))"
            c.body = title
            c.sound = .default
        }
        let request = UNNotificationRequest(identifier: "run", content: c, trigger: nil)
        Task {
            // Asked the first time there is something to say, not at launch.
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    /// The bar is on screen, so there's nothing left to tell.
    func clear() { center.removeDeliveredNotifications(withIdentifiers: ["run"]) }

    private static func line(_ s: String) -> String {
        String((s.split(whereSeparator: \.isNewline).first ?? "").prefix(120))
    }

    private func reopen() { open() }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await reopen()
    }
}
