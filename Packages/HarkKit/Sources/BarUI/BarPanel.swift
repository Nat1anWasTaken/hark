import AppKit

/// Floats over other apps and takes typing without activating Hark, so the
/// app you came from stays in front.
final class BarPanel: NSPanel {
    var onKeyEquivalent: (NSEvent) -> Bool = { _ in false }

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

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The empty margin may reach past the edges of the screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKeyEquivalent(event) || super.performKeyEquivalent(with: event)
    }
}
