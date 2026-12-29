import AVFoundation
import Speech
import STTCore
import STTTesting
import Testing
@testable import STTProviders

/// Checks every provider's settings, so a new one can't ship broken.
@Test func providersAreWellFormed() {
    #expect(Set(Providers.all.map(\.id)).count == Providers.all.count, "duplicate id")
    for p in Providers.all {
        let s = p.filled(Settings())
        let fields = p.fields(s)
        #expect(Set(fields.map(\.key)).count == fields.count, "\(p.id): duplicate field")
        #expect(p.filled(s) == s, "\(p.id): defaults don't settle")
        #expect(fields.contains { $0.kind == .secret } == (p.environmentKey != nil), "\(p.id)")
        for f in fields {
            #expect(!f.label.isEmpty, "\(p.id).\(f.key)")
            switch f.kind {
            case .select(let d, let options, let custom, _):
                #expect(custom || options.contains { $0.value == d }, "\(p.id).\(f.key): default not in options")
                #expect(Set(options.map(\.value)).count == options.count, "\(p.id).\(f.key): duplicate option")
            case .int(let d, let range, _): #expect(range.contains(d), "\(p.id).\(f.key)")
            case .double(let d, let range, _): #expect(range.contains(d), "\(p.id).\(f.key)")
            default: break
            }
        }
        if p.needsKey { #expect(throws: STTError.self) { try p.apiKey(s) } }
    }
}

/// The real thing, on this Mac, with a synthetic voice. Virtual machines, such
/// as the CI runners, have no on-device transcriber.
@Test(.enabled(if: SpeechTranscriber.isAvailable, "no on-device transcriber"), .timeLimit(.minutes(1))) func appleTranscribes() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "hark-say-\(UUID()).wav")
    defer { try? FileManager.default.removeItem(at: file) }
    let say = Process()
    say.executableURL = URL(filePath: "/usr/bin/say")
    say.arguments = ["-v", "Samantha", "-o", file.path, "--data-format=LEI16@16000", "Please run all of the tests and fix whatever is broken."]
    try say.run()
    say.waitUntilExit()
    let audio = try AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: true)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
    try audio.read(into: buffer)
    let samples = Array(UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength)))
    let chunks = stride(from: 0, to: samples.count, by: 800).map { Array(samples[$0..<min($0 + 800, samples.count)]) }

    let p = Apple()
    var s = p.filled(Settings())
    s["language"] = "en-US"
    let r = Recorder()
    await transcribe(p, s, .holding(chunks), r.sink)
    #expect(r.events.last == .ended(nil))
    var said = Joiner()
    r.finals.forEach { said.add($0) }
    #expect(said.text.lowercased().contains("run all of the tests"), "\(r.events)")
}
