import Foundation

public struct NativeWorktreeScope: Sendable, Hashable {
    public let root: String

    public init(workspacePath: String) {
        root = URL(filePath: workspacePath, directoryHint: .isDirectory)
            .standardizedFileURL.resolvingSymlinksInPath().path
    }

    public func resolve(_ given: String) throws -> URL {
        let trimmed = given.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." { return URL(filePath: root, directoryHint: .isDirectory) }
        guard !trimmed.split(separator: "/").contains("..") else {
            throw NativeToolFailure("\(given) climbs out with \"..\". Give a path inside the working directory \(root).")
        }
        let candidate = trimmed.hasPrefix("/")
            ? URL(filePath: trimmed)
            : URL(filePath: root, directoryHint: .isDirectory).appending(path: trimmed)
        guard let contained = Self.contained(candidate, inside: root) else {
            throw NativeToolFailure("\(given) is outside the working directory \(root), so it was not touched.")
        }
        return contained
    }

    public func resolveForChange(_ given: String) throws -> URL {
        let url = try resolve(given)
        guard !relative(url).split(separator: "/").contains(where: { $0.lowercased() == ".git" }) else {
            throw NativeToolFailure("\(given) is inside .git, which the file tools do not change. Use git_commit or shell_exec for git.")
        }
        return url
    }

    public func relative(_ url: URL) -> String {
        let path = url.path
        guard path.hasPrefix(root) else { return path }
        let rest = path.dropFirst(root.count).drop { $0 == "/" }
        return rest.isEmpty ? "." : String(rest)
    }

    private static func contained(_ candidate: URL, inside root: String) -> URL? {
        let base = URL(filePath: root, directoryHint: .isDirectory)
        var existing = candidate.standardizedFileURL
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path) {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: existing.path)) != nil { return nil }
            let parent = existing.deletingLastPathComponent()
            guard parent.path != existing.path else { return nil }
            missing.insert(existing.lastPathComponent, at: 0)
            existing = parent
        }
        let resolved: URL
        if existing.resolvingSymlinksInPath().path == root {
            resolved = base
        } else if let inside = ContainedPath.resolve(existing, inside: base) {
            resolved = inside
        } else {
            return nil
        }
        return missing.reduce(resolved) { $0.appending(path: $1) }
    }
}

public struct NativeToolFailure: Error, Sendable, Hashable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}
