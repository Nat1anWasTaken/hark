@preconcurrency import AVFoundation
import STTCore

public enum Microphone {
    /// Whether it may be used. Asks the first time.
    public static func isAllowed() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }
    /// Whether that's settled already, so nothing has to be asked.
    public static var isKnownAllowed: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
}

/// Records the microphone from when it's made until it's finished. There is
/// one per dictation, so the end of one can't disturb the next.
public final class Recording {
    /// People let go of the key while still saying the last sound.
    private static let tail = Duration.milliseconds(180)

    private let feed: AudioFeed
    private let rate: Int
    private let level: @MainActor (Float) -> Void
    private var engine: AVAudioEngine?
    private var resampler: Resampler?
    private var observer: (any NSObjectProtocol)?

    /// - Parameters:
    ///   - level: gets the loudness from 0 to 1 about twenty times a second.
    ///   - interrupted: the input changed, such as headphones being taken
    ///     off, and couldn't be picked up again.
    public init(rate: Int, into feed: AudioFeed, level: @escaping @MainActor (Float) -> Void, interrupted: @escaping @MainActor () -> Void) throws {
        self.feed = feed
        self.rate = rate
        self.level = level
        let engine = AVAudioEngine()
        self.engine = engine
        try start(engine)
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // The new input can have another format, so tap it afresh.
                guard let self, let engine = self.engine else { return }
                engine.inputNode.removeTap(onBus: 0)
                self.resampler?.flush().forEach(feed.push)
                do { try self.start(engine) } catch { self.stop(); interrupted() }
            }
        }
    }

    private func start(_ engine: AVAudioEngine) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw STTError("找不到麥克風。") }
        let resampler = try Resampler(from: format, rate: rate)
        self.resampler = resampler
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 20), format: format, block: resampler.block { [feed, level] samples in
            feed.push(samples)
            let loudness = Resampler.loudness(samples)
            DispatchQueue.main.async { MainActor.assumeIsolated { level(loudness) } }
        })
        engine.prepare()
        try engine.start()
    }

    /// Record the last moment, then stop and end the feed.
    public func finish() {
        Task {
            try? await Task.sleep(for: Self.tail)
            stop()
        }
    }

    private func stop() {
        guard let engine else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        // Dropped, not kept: an idle engine still holds the device.
        self.engine = nil
        resampler?.flush().forEach(feed.push)
        resampler = nil
        feed.finish()
    }
}

/// Turns what the device delivers into chunks of 50 ms of mono 16-bit audio.
nonisolated final class Resampler: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let target: AVAudioFormat
    private let size: Int
    /// Less than a chunk, waiting for more.
    private var held: [Int16] = []
    private let lock = NSLock()

    init(from source: AVAudioFormat, rate: Int) throws {
        target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: true)!
        guard let c = AVAudioConverter(from: source, to: target) else { throw STTError("無法使用這個麥克風的格式。") }
        converter = c
        // Some interfaces have many inputs; the first is the microphone, and
        // mixing in the silent others would only make it quieter.
        if source.channelCount > 2 { c.channelMap = [0] } else { c.downmix = true }
        size = rate / 20
    }

    /// Runs on the audio thread.
    func block(_ use: @escaping @Sendable ([Int16]) -> Void) -> AVAudioNodeTapBlock {
        { [self] buffer, _ in convert(buffer).forEach(use) }
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> [[Int16]] {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        nonisolated(unsafe) var given = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : buffer
        }
        lock.lock()
        defer { lock.unlock() }
        held.append(contentsOf: UnsafeBufferPointer(start: out.int16ChannelData![0], count: Int(out.frameLength)))
        var chunks: [[Int16]] = []
        while held.count >= size {
            chunks.append(Array(held.prefix(size)))
            held.removeFirst(size)
        }
        return chunks
    }

    /// What's left of the last chunk, once no more is coming.
    func flush() -> [[Int16]] {
        lock.lock()
        defer { lock.unlock(); held = [] }
        return held.isEmpty ? [] : [held]
    }

    /// 0 for a quiet room up to 1 for loud speech.
    static func loudness(_ samples: [Int16]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(Float(0)) { let x = Float($1) / 32768; return $0 + x * x }
        let db = 10 * log10(max(sum / Float(samples.count), 1e-9))
        return min(max((db + 50) / 35, 0), 1)
    }
}
