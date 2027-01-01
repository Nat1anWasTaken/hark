import Foundation
import STTCore
import Testing
@testable import HarkConfig

@Test func settingsRoundTripWithoutKeys() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/settings.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    #expect(AppSettings.load(from: url) == (AppSettings(), nil))
    var s = AppSettings()
    s.defaultProfile = "pi"
    s.barPosition = "bottom"
    s.barMaxHeight = 800
    s.speech.providers["soniox"] = Settings(["api_key": "secret!", "model": "m", "n": 3])
    s.polish.isOn = true
    s.polish.words = ["Hark"]
    s.polish.services["groq"] = Settings(["api_key": "secret!", "model": "m"])
    try s.save(to: url)
    #expect(try !String(contentsOf: url, encoding: .utf8).contains("secret!"))
    s.speech.providers["soniox"]?.values["api_key"] = nil
    s.polish.services["groq"]?.values["api_key"] = nil
    #expect(AppSettings.load(from: url) == (s, nil))
}

@Test func brokenSettingsAreSetAside() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/settings.json")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try Data("{ oops".utf8).write(to: url)
    #expect(AppSettings.load(from: url) == (AppSettings(), nil))
    #expect(AppSettings.load(from: url) == (AppSettings(), nil), "the same mistake needs no second copy")
    try Data("{ again".utf8).write(to: url)
    #expect(AppSettings.load(from: url) == (AppSettings(), nil))
    #expect(try String(contentsOf: url.appendingPathExtension("bak"), encoding: .utf8) == "{ oops")
    #expect(try String(contentsOf: url.appendingPathExtension("bak2"), encoding: .utf8) == "{ again")
}

@Test func unreadableSettingsAreNotReplaced() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/settings.json")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try Data("{}".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
    #expect(AppSettings.load(from: url).blocked != nil)
}
