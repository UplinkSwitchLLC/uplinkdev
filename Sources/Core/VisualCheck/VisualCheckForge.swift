import Foundation

public enum VisualCheckForge: Sendable, Hashable {
    case gitLab(host: String, project: String)
    case gitHub
    case other

    public var uploadsPictures: Bool {
        if case .gitLab = self { return true }
        return false
    }

    public var pullRequestNoun: String {
        switch self {
        case .gitLab: "merge request"
        case .gitHub, .other: "pull request"
        }
    }

    public static func of(worktree: String) async -> VisualCheckForge {
        let context = try? await Git.repositoryContext(in: worktree)
        return detect(remoteURL: context?.baseRemoteURL)
    }

    public static func detect(remoteURL: String?) -> VisualCheckForge {
        guard let remoteURL, let (host, path) = split(remoteURL) else { return .other }
        let lowered = host.lowercased()
        if GitLabHosts.isGitLab(lowered) {
            guard !path.isEmpty else { return .other }
            return .gitLab(host: lowered, project: path)
        }
        if lowered == "github.com" || lowered.hasSuffix(".github.com") { return .gitHub }
        return .other
    }

    private static func split(_ remote: String) -> (String, String)? {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let scheme = url.scheme, ["https", "http", "ssh"].contains(scheme), let host = url.host() {
            return (host, project(url.path()))
        }
        guard !trimmed.contains("://"), let colon = trimmed.firstIndex(of: ":") else { return nil }
        let left = trimmed[..<colon]
        let host = left.split(separator: "@").last.map(String.init) ?? String(left)
        guard !host.isEmpty, !host.contains("/") else { return nil }
        return (host, project(String(trimmed[trimmed.index(after: colon)...])))
    }

    private static func project(_ path: String) -> String {
        var cleaned = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleaned.hasSuffix(".git") { cleaned.removeLast(4) }
        return cleaned
    }
}
