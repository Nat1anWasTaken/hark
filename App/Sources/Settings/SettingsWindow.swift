import AppKit
import SwiftUI

/// The settings window. Made when opened and let go when closed, so SwiftUI
/// costs nothing the rest of the time.
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: SettingsModel

    init(_ model: SettingsModel) { self.model = model }

    func show(activating: Bool = true) {
        if window == nil {
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            tabs.addTabViewItem(tab("一般", "gearshape", GeneralPane(model: model)))
            tabs.addTabViewItem(tab("Profiles", "terminal", ProfilesPane(model: model)))
            tabs.addTabViewItem(tab("語音", "mic", SpeechPane(model: model)))
            tabs.addTabViewItem(tab("快捷鍵", "keyboard", ShortcutsPane(model: model)))
            let w = NSWindow(contentViewController: tabs)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.toolbarStyle = .preference
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        guard activating else { window?.orderBack(nil); return }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    #if DEMO
    func close() { window?.close() }

    /// Picture each tab without bringing the window to the front.
    func pictures(_ dir: String) async {
        show(activating: false)
        guard let window, let tabs = window.contentViewController as? NSTabViewController else { return }
        for i in tabs.tabViewItems.indices {
            tabs.selectedTabViewItemIndex = i
            try? await Task.sleep(for: .milliseconds(700))
            let p = Process()
            p.executableURL = URL(filePath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", "\(dir)/settings-\(i).png"]
            try? p.run()
            while p.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
        }
    }
    #endif

    private func tab(_ title: String, _ symbol: String, _ view: some View) -> NSTabViewItem {
        let host = NSHostingController(rootView: view)
        host.title = title
        host.sizingOptions = .preferredContentSize
        let item = NSTabViewItem(viewController: host)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
    }
}
