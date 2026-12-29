@preconcurrency import AVFoundation
import Speech
import STTCore

/// The transcriber built into macOS. Runs on this Mac, in a system process,
/// with models the system downloads and shares between apps.
struct Apple: STTProvider {
    let id = "apple"
    let name = "Apple（這台 Mac）"
    let mode = Mode.local
    let environmentKey: String? = nil

    /// Languages it has models for. Asking the system is asynchronous, so
    /// the full list comes from `fetchOptions`.
    private static let common = ["zh-TW", "en-US", "ja-JP", "zh-HK", "zh-CN", "ko-KR"].map { Choice($0, Languages.name($0)) }

    static var preferred: String {
        for l in Locale.preferredLanguages {
            let locale = Locale(identifier: l)
            let language = locale.language.languageCode?.identifier ?? ""
            if language == "zh" { return locale.region?.identifier == "HK" ? "zh-HK" : locale.language.script == .hanSimplified ? "zh-CN" : "zh-TW" }
            if let c = common.first(where: { $0.value.hasPrefix(language + "-") }) { return c.value }
        }
        return "en-US"
    }

    func fields(_ s: Settings) -> [Field] {
        [
            .select("language", "語言", "一次辨識一種語言；中文模型也聽得懂夾雜的英文單字。第一次使用時，macOS 會先下載模型。", default: Self.preferred, Self.common, custom: true, source: "languages"),
            .tags("terms", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, Nathan"),
        ]
    }

    func fetchOptions(_ source: String, _ s: Settings) async throws -> [Choice] {
        await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
            .map { Choice($0, Languages.name($0)) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    func testKey(_ s: Settings) async throws { _ = try await locale(s) }

    private func locale(_ s: Settings) async throws -> Locale {
        guard SpeechTranscriber.isAvailable else { throw STTError("這台 Mac 不支援本機語音辨識。") }
        let wanted = s.text("language") ?? Self.preferred
        guard let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: wanted)) else {
            throw STTError("macOS 沒有「\(Languages.name(wanted))」的本機模型。")
        }
        return l
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let transcriber = SpeechTranscriber(locale: try await locale(s), preset: .progressiveTranscription)
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            sink.info("正在下載語音模型…")
            try await install.downloadAndInstall()
        }
        let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true)!
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: source) else {
            throw STTError("無法準備本機語音辨識。")
        }
        let converter = format == source ? nil : AVAudioConverter(from: source, to: format)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let terms = s.list("terms")
        if !terms.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = terms
            try await analyzer.setContext(context)
        }
        let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: inputs)
        sink.connected()

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for try await r in transcriber.results {
                        let text = String(r.text.characters)
                        if r.isFinal { sink.final(text) } else { sink.interim(text) }
                    }
                }
                while let chunk = await audio.next() {
                    if let b = Self.buffer(chunk, source, format, converter) { feed.yield(AnalyzerInput(buffer: b)) }
                }
                feed.finish()
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                try await group.waitForAll()
            }
        } catch {
            feed.finish()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private static func buffer(_ samples: [Int16], _ from: AVAudioFormat, _ to: AVAudioFormat, _ converter: AVAudioConverter?) -> AVAudioPCMBuffer? {
        guard let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { input.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        guard let converter else { return input }
        let capacity = AVAudioFrameCount(Double(samples.count) * to.sampleRate / from.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var given = false
        converter.convert(to: output, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : input
        }
        return output.frameLength > 0 ? output : nil
    }
}
