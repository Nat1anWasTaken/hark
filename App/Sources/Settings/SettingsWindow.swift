import AppKit
import SwiftUI

/// The settings window. Made when opened and let go when closed, so SwiftUI
/// costs nothing the rest of the time.
final class SettingsWindow: NSObject, NSWindowDelegate {
    /// Every tab is this wide. The tab buttons are centred, so they'd move
    /// under the pointer if the width changed.
    static let paneWidth: CGFloat = 760

    private var window: NSWindow?
    private let model: SettingsModel

    init(_ model: SettingsModel) { self.model = model }

    /// Also when it's minimized.
    var isOpen: Bool { window != nil }

    func show(activating: Bool = true) {
        if window == nil {
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            tabs.addTabViewItem(tab("一般", "gearshape", GeneralPane(model: model)))
            tabs.addTabViewItem(tab("Profiles", "terminal", ProfilesPane(model: model)))
            tabs.addTabViewItem(tab("語音", "mic", SpeechPane(model: model)))
            tabs.addTabViewItem(tab("潤飾", "wand.and.stars", PolishPane(model: model)))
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
        // While it's open, Hark is in the Dock and has menus like other apps.
        // Set every time: AppKit puts in a menu of its own when there's none.
        NSApp.mainMenu = .forSettings()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        // Activating is only a request, and macOS may turn it down or be late
        // with it. Come to the front either way.
        window?.orderFrontRegardless()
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
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

private extension NSMenu {
    static func forSettings() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "隱藏 Hark", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "結束 Hark", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let edit = NSMenu(title: "編輯")
        edit.addItem(withTitle: "還原", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪下", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷貝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "貼上", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全選", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let window = NSMenu(title: "視窗")
        window.addItem(withTitle: "關閉", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "縮到最小", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")

        let main = NSMenu()
        for menu in [app, edit, window] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }
}
