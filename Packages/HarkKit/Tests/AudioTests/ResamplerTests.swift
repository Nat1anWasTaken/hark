import AVFoundation
import STTTesting
import Testing
@testable import Audio

/// A second of a 440 Hz tone on the first channel, in pieces like a device
/// delivers them.
private func run(rate: Double, channels: AVAudioChannelCount, to target: Int) throws -> [[Int16]] {
    let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels)!
    let format = channels > 2 ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
        : AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
    let r = try Resampler(from: format, rate: target)
    var chunks: [[Int16]] = []
    let size = Int(rate / 20), total = Int(rate)
    for start in stride(from: 0, to: total, by: size) {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size))!
        b.frameLength = b.frameCapacity
        for c in 0..<Int(channels) {
            for i in 0..<size { b.floatChannelData![c][i] = c == 0 || channels == 2 ? Float(sin(Double(start + i) * 2 * .pi * 440 / rate)) * 0.5 : 0 }
        }
        chunks += r.convert(b)
    }
    let rest = r.flush()
    #expect(rest.count <= 1 && r.flush().isEmpty && rest.allSatisfy { $0.count < target / 20 })
    return chunks
}

@Test(arguments: [(48_000.0, 1), (44_100, 2), (24_000, 1), (16_000, 1), (96_000, 8)], [16_000, 24_000])
func resamples(device: (rate: Double, channels: Int), target: Int) throws {
    let chunks = try run(rate: device.rate, channels: AVAudioChannelCount(device.channels), to: target)
    #expect(chunks.allSatisfy { $0.count == target / 20 })
    let all = chunks.flatMap { $0 }
    // The converter may keep a little back, but nothing goes missing.
    #expect(all.count > target * 9 / 10 && all.count <= target)
    // Same pitch and loudness as before: 440 Hz crosses zero 880 times a second.
    let middle = all[(target / 5)..<(target * 4 / 5)]
    let crossings = zip(middle, middle.dropFirst()).count { ($0 < 0) != ($1 < 0) }
    #expect(abs(Double(crossings) / Double(middle.count) * Double(target) - 880) < 10)
    #expect((middle.max() ?? 0) > 14_000 && (middle.max() ?? 0) < 18_500)
}

@Test func loudnessRange() {
    #expect(Resampler.loudness([Int16](repeating: 0, count: 800)) == 0)
    #expect(Resampler.loudness([]) == 0)
    #expect(Resampler.loudness(tone(800)) > 0.9)
    #expect(Resampler.loudness(tone(800).map { $0 / 40 }) < 0.5)
}
