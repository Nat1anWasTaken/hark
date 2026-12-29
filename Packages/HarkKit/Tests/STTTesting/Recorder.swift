import Foundation
import STTCore

/// Collects what a provider reports.
public final class Recorder: Sendable {
    private let seen = Locked<[STTEvent]>([])
    public let sink: EventSink

    public init() {
        let seen = seen
        sink = EventSink { e in seen.with { $0.append(e) } }
    }

    public var events: [STTEvent] { seen.with { $0 } }
    public var finals: [String] { events.compactMap { if case .final(let s) = $0 { s } else { nil } } }
    /// The text still being worked out, as it stands now.
    public var interim: String {
        events.reduce("") { now, e in
            switch e {
            case .interim(let s): s
            case .final: ""
            default: now
            }
        }
    }
    public var warnings: [String] { events.compactMap { if case .warning(let s) = $0 { s } else { nil } } }
}

extension AudioFeed {
    /// A feed that already holds everything it will ever get.
    public static func holding(_ chunks: [[Int16]]) -> AudioFeed {
        let f = AudioFeed()
        chunks.forEach(f.push)
        f.finish()
        return f
    }
}

/// Something loud enough to count as speech.
public func tone(_ n: Int) -> [Int16] { (0..<n).map { Int16(sin(Double($0) * 0.1) * 8000) } }
