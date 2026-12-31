@testable import BarUI

extension TranscriptView {
    /// Show everything that came in, over as many frames as that takes: each
    /// only has a few milliseconds, which on a busy machine isn't much.
    func drain() { while !isDrained { flush() } }
}
