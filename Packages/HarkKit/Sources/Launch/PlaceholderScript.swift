import Foundation

/// Asks a profile's `placeholder` script what an empty prompt should say.
public enum PlaceholderScript {
    private static let maxOutput = 16 * 1024
    static let maxLength = 200

    /// - Parameter variables: what the script is told, as environment variables.
    /// - Returns: the first line with something on it. Nil without a script, or
    ///   if it had nothing to say; one that takes too long is stopped, and what
    ///   it said until then counts.
    @concurrent
    public static func run(
        _ profile: Profile, variables: [String: String] = [:], environment: LoginEnvironment = .shared, timeout: Duration = .seconds(5)
    ) async -> String? {
        guard let source = profile.placeholderSource else { return nil }
        let env = await environment.values().merging(variables) { $1 }
        let directory = (profile.cwd as NSString).expandingTildeInPath
        guard !Task.isCancelled,
              let child = try? ChildProcess(profile.shellPath, ["-c", "cd -- \"$0\" || exit 1\n" + source, directory], environment: env) else { return nil }
        let limit = Task {
            try await Task.sleep(for: timeout)
            child.terminate()
        }
        defer { limit.cancel() }
        let output = await withTaskCancellationHandler {
            var data = Data()
            for await d in child.output {
                data.append(d)
                if data.count > maxOutput { child.terminate(); break }
            }
            return data
        } onCancel: {
            child.terminate()
        }
        return Task.isCancelled ? nil : firstLine(output)
    }

    static func firstLine(_ output: Data) -> String? {
        String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .map { String($0.prefix(maxLength)) }
    }
}
