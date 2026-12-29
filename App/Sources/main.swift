import AppKit

let app = NSApplication.shared
guard SingleInstance.claim() else { exit(0) }
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
