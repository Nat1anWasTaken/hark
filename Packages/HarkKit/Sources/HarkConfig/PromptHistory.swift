import Foundation

/// The prompts sent so far, oldest first. Kept out of `ProfileStore.home`:
/// that folder may well be in a dotfiles repo, and prompts are private.
public struct PromptHistory: Sendable {
    static let limit = 200

    public private(set) var prompts: [String]
    private let url: URL

    public static var url: URL { .applicationSupportDirectory.appending(path: "Hark/history.json") }

    public init(url: URL = url) {
        self.url = url
        prompts = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: url))) ?? []
    }

    /// Sending the same thing again doesn't add to it. If it can't be saved,
    /// it still lasts until Hark quits.
    public mutating func add(_ prompt: String) {
        guard prompt != prompts.last else { return }
        prompts = Array((prompts + [prompt]).suffix(Self.limit))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(prompts).write(to: url, options: .atomic)
    }

    public mutating func clear() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {}
        prompts = []
    }
}
