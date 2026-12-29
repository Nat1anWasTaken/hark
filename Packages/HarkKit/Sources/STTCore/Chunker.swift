import Foundation

/// Cuts audio into utterances by loudness, for services that only take whole
/// clips.
public struct Chunker: Sendable {
    private let rate: Int
    private let threshold: Double
    private let silence: Int
    private let longest: Int
    private let shortest: Int
    private let lead: Int

    /// The moment before speech is noticed, so its start isn't cut off.
    private var before: [Int16] = []
    private var buffer: [Int16] = []
    public private(set) var inSpeech = false
    private var quiet = 0
    private var spoken = 0
    /// The buffer goes on from a piece that was cut for its length.
    private var continues = false

    public init(rate: Int, threshold: Double, silenceMs: Int, maxSeconds: Double) {
        self.rate = rate
        self.threshold = threshold
        silence = rate * silenceMs / 1000
        longest = Int(Double(rate) * max(maxSeconds, 2))
        shortest = rate / 4
        lead = rate * 3 / 10
    }

    static func decibels(_ samples: [Int16]) -> Double {
        guard !samples.isEmpty else { return -100 }
        let sum = samples.reduce(0.0) { let x = Double($1) / 32768; return $0 + x * x }
        return 20 * log10(max((sum / Double(samples.count)).squareRoot(), 1e-9))
    }

    /// Add audio; returns an utterance when one ends.
    public mutating func push(_ chunk: [Int16]) -> [Int16]? {
        let voiced = Self.decibels(chunk) > threshold
        guard inSpeech else {
            if voiced {
                inSpeech = true
                buffer = before + chunk
                before = []
                quiet = 0
                spoken = chunk.count
            } else {
                before += chunk
                if before.count > lead { before.removeFirst(before.count - lead) }
            }
            return nil
        }
        buffer += chunk
        if voiced {
            quiet = 0
            spoken += chunk.count
        } else {
            quiet += chunk.count
        }
        if quiet >= silence {
            inSpeech = false
            defer { continues = false }
            guard spoken >= (continues ? shortest * 2 / 5 : shortest) else {
                // A click or a cough.
                buffer = []
                return nil
            }
            return take()
        }
        if buffer.count >= longest {
            // Still speaking: the next chunk carries on.
            continues = true
            return take()
        }
        return nil
    }

    /// The audio ended: whatever speech is left.
    public mutating func flush() -> [Int16]? {
        defer { inSpeech = false; continues = false; buffer = [] }
        // Someone stopping right after a short word meant to say it, so less
        // is enough here: 0.1 s.
        return inSpeech && spoken >= shortest * 2 / 5 ? take() : nil
    }

    private mutating func take() -> [Int16]? {
        guard !buffer.isEmpty else { return nil }
        // Keep only a short tail of the silence.
        buffer.removeLast(min(max(quiet - rate / 5, 0), buffer.count))
        defer { buffer = []; quiet = 0; spoken = 0 }
        return buffer
    }
}

/// Mono 16-bit samples as a WAV file.
public func wav(_ samples: [Int16], rate: Int) -> Data {
    let size = UInt32(samples.count * 2)
    var d = Data(capacity: 44 + samples.count * 2)
    func add(_ v: some FixedWidthInteger) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: "RIFF".utf8)
    add(36 + size)
    d.append(contentsOf: "WAVEfmt ".utf8)
    add(UInt32(16))
    add(UInt16(1)) // PCM
    add(UInt16(1)) // mono
    add(UInt32(rate))
    add(UInt32(rate * 2))
    add(UInt16(2))
    add(UInt16(16))
    d.append(contentsOf: "data".utf8)
    add(size)
    d.append(AudioFeed.bytes(samples))
    return d
}
