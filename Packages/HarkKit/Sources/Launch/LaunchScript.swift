import Foundation

/// The file a run executes. It carries everything the command needs, so
/// whatever opens it only has to be able to run a file.
public struct LaunchScript: Sendable {
    public let url: URL

    public static let folder = FileManager.default.temporaryDirectory.appending(path: "hark", directoryHint: .isDirectory)

    /// Any text as one literal shell word.
    static func quote(_ s: String) -> String {
        // By scalar, not by character: a quote with a combining mark or a
        // joiner after it is another character to Swift but still a quote to
        // the shell.
        var out = "'"
        for c in s.unicodeScalars {
            switch c {
            // Shells can't hold NUL in a variable; it would cut the text short.
            case "\0": break
            case "'": out += "'\\''"
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "'"
    }

    static func source(_ profile: Profile, prompt: String, directory: String, path: String) -> String {
        """
        #!\(profile.shellPath)
        rm -f -- "$0"
        export PATH=\(quote(path))
        PROMPT=\(quote(prompt))
        cd -- \(quote(directory)) || exit 1
        \(profile.run)

        """
    }

    public init(_ profile: Profile, prompt: String, path: String) throws {
        try profile.validate()
        let directory = (profile.cwd as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw LaunchError("找不到工作目錄「\(profile.cwd)」。")
        }
        guard FileManager.default.isExecutableFile(atPath: profile.shellPath) else {
            throw LaunchError("找不到 shell「\(profile.shellPath)」。")
        }
        let folder = Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Terminal only runs files with this extension.
        url = folder.appending(path: "\(UUID().uuidString).command")
        let body = Data(Self.source(profile, prompt: prompt, directory: directory, path: path).utf8)
        // Private from the start: created with its final mode, never replaced.
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o700)
        guard fd >= 0 else { throw LaunchError("無法建立暫存腳本：\(String(cString: strerror(errno)))") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: body)
            try file.close()
        } catch {
            delete()
            throw error
        }
    }

    public func delete() { try? FileManager.default.removeItem(at: url) }

    /// Remove scripts that nothing ever ran. A terminal may take a while to
    /// start, so recent ones are left alone.
    public static func sweep(olderThan age: TimeInterval = 3600, in folder: URL = folder, now: Date = .now) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "command" {
            let made = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let made, now.timeIntervalSince(made) > age { try? FileManager.default.removeItem(at: file) }
        }
    }
}
