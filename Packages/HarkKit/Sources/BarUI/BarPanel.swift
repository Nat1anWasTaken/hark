import AppKit

/// Floats over other apps and takes typing without activating Hark, so the
/// app you came from stays in front.
final class BarPanel: NSPanel {
    var onKeyEquivalent: (NSEvent) -> Bool = { _ in false }
    /// Which modifier keys are down by now.
    var onFlags: (NSEvent.ModifierFlags) -> Void = { _ in }
    /// Off while there's nothing to type into.
    var takesKeys = true

    init(size: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        // The glass draws its own; a window shadow would be recomputed for
        // every frame the surface changes shape.
        hasShadow = false
        level = .modalPanel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        title = "Hark"
    }

    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }

    /// Give the keyboard back to the app in front, but stay on screen. Only a
    /// key window that goes away does that, so another one does.
    func giveUpKeys() {
        takesKeys = false
        guard isKeyWindow else { return }
        let other = BarPanel(size: NSSize(width: 1, height: 1))
        other.alphaValue = 0
        other.makeKeyAndOrderFront(nil)
        other.orderOut(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { onFlags(event.modifierFlags) }
        // ⌃⇥ may come as an ordinary key, and the text would take it.
        if event.type == .keyDown, event.keyCode == 48, event.modifierFlags.contains(.control), onKeyEquivalent(event) { return }
        super.sendEvent(event)
    }

    /// The empty margin may reach past the edges of the screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKeyEquivalent(event) || super.performKeyEquivalent(with: event)
    }
}
