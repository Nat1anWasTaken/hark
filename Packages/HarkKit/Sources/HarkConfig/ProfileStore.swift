import Foundation
import Launch

/// Profiles on disk, one JSON5 file each. They're read when needed, so
/// there is nothing to watch or keep in memory.
public struct ProfileStore: Sendable {
    public struct Entry: Sendable, Identifiable {
        /// The file name without its extension.
        public var id: String
        public var result: Result<Profile, LaunchError>
        public var name: String { (try? result.get().name) ?? id }
    }

    public let folder: URL

    public static var home: URL {
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil }
        return (base ?? URL.homeDirectory.appending(path: ".config")).appending(path: "hark", directoryHint: .isDirectory)
    }

    public init(folder: URL = home.appending(path: "profiles", directoryHint: .isDirectory)) { self.folder = folder }

    public func url(_ id: String) -> URL { folder.appending(path: id + ".json5") }

    public func list() -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json5" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { id in Entry(id: id, result: Result { try load(id) }.mapError { $0 as? LaunchError ?? .init($0.localizedDescription) }) }
    }

    public func load(_ id: String) throws -> Profile {
        guard let data = try? Data(contentsOf: url(id)) else { throw LaunchError("找不到 profile「\(id)」。請在設定裡選一個。") }
        do {
            return try Profile.parse(data)
        } catch let e as LaunchError {
            throw e
        } catch {
            throw LaunchError("無法讀取 \(id).json5：\(Self.explain(error))")
        }
    }

    /// Decoding errors, in words that point at the mistake.
    private static func explain(_ error: any Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): "缺少「\(key.stringValue)」。"
        case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c):
            "「\(c.codingPath.map(\.stringValue).joined(separator: "."))」的格式不對。"
        case DecodingError.dataCorrupted(let c):
            (c.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String ?? c.debugDescription
        default: error.localizedDescription
        }
    }

    public func save(_ profile: Profile, as id: String) throws {
        try profile.validate()
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        try write(e.encode(profile), id)
    }

    private func write(_ data: Data, _ id: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Written through a link, so a file kept in a dotfiles repo stays one.
        try data.write(to: url(id).resolvingSymlinksInPath(), options: .atomic)
    }

    public func delete(_ id: String) throws { try FileManager.default.trashItem(at: url(id), resultingItemURL: nil) }

    /// A free id for a new profile called `name`.
    public func newID(for name: String) -> String {
        let base = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        let stem = base.isEmpty ? "profile" : base
        var id = stem, n = 2
        while FileManager.default.fileExists(atPath: url(id).path) { id = "\(stem)-\(n)"; n += 1 }
        return id
    }

    /// Whether saving from the settings would lose comments.
    public func hasComments(_ id: String) -> Bool {
        (try? String(contentsOf: url(id), encoding: .utf8)).map(Self.hasComments) ?? false
    }

    static func hasComments(_ json5: String) -> Bool {
        var quote: Character?
        var last: Character = " "
        var escaped = false
        for c in json5 {
            if let q = quote {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == q { quote = nil }
                last = " "
                continue
            }
            if c == "\"" || c == "'" { quote = c }
            if last == "/", c == "/" || c == "*" { return true }
            last = c
        }
        return false
    }

    /// Put the starting profiles in place the first time Hark runs.
    public func installTemplates() throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        for t in Template.all { try write(Data(t.json5.utf8), t.id) }
    }
}
