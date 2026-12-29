import STTCore
import STTTesting
import Testing
@testable import STTProviders

@Test func sonioxHoldsWordPiecesUntilTheSentenceEnds() throws {
    let r = Recorder()
    var h = Soniox.Handler()
    _ = try h.message(#"{"tokens":[{"text":"Hel","is_final":true},{"text":"lo","is_final":true},{"text":" wor","is_final":false}]}"#, r.sink)
    #expect(r.finals.isEmpty)
    #expect(r.interim == "Hello wor")
    _ = try h.message(#"{"tokens":[{"text":" world.","is_final":true},{"text":" Hi","is_final":true}]}"#, r.sink)
    #expect(r.finals == ["Hello world."])
    #expect(r.interim == " Hi")
    #expect(try h.message(#"{"tokens":[],"finished":true}"#, r.sink) == .done)
    #expect(r.finals.last == "Hi")
    #expect(h.finished)
}

@Test func sonioxShowsTranslationOnly() throws {
    let r = Recorder()
    var h = Soniox.Handler(translated: true)
    _ = try h.message(#"{"tokens":[{"text":"Hola.","is_final":true,"translation_status":"original"},{"text":"Hello.","is_final":true,"translation_status":"translation"}]}"#, r.sink)
    #expect(r.finals == ["Hello."])
}

@Test func sonioxErrorsStopTheSession() {
    var h = Soniox.Handler()
    #expect(throws: STTError("Invalid API key.（401）")) {
        try h.message(#"{"tokens":[],"error_code":401,"error_message":"Invalid API key."}"#, Recorder().sink)
    }
}

@Test func sonioxStartMessage() {
    var s = Soniox().filled(Settings())
    s["terms"] = Settings.parseTags("Kubernetes")
    let m = Soniox.start(s)
    #expect(m["model"] == "stt-rt-v6" && m["audio_format"] == "pcm_s16le" && m["enable_speaker_diarization"] == false)
    #expect(m["context"]["terms"][0] == "Kubernetes")
    #expect(m["translation"].isNull && m["language_hints"].isNull)
    s["language_hints"] = ["en"]
    #expect(Soniox().fields(s).contains { $0.key == "language_hints_strict" })
}

@Test func sonioxKeepsAnUnfinishedSentence() throws {
    let r = Recorder()
    var h = Soniox.Handler()
    _ = try h.message(#"{"tokens":[{"text":"Open the file","is_final":true}]}"#, r.sink)
    h.closed(r.sink)
    #expect(r.finals == ["Open the file"])
}
