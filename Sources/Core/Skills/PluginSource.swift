import Foundation

public struct PluginSource: Sendable, Hashable, Codable {
    public let owner: String
    public let repository: String
    public let ref: String?
    public let subdirectory: String?

    public init(owner: String, repository: String, ref: String? = nil, subdirectory: String? = nil) {
        self.owner = owner
        self.repository = repository
        self.ref = ref
        self.subdirectory = subdirectory
    }

    public static let hosts: Set<String> = ["github.com", "www.github.com"]

    public var cloneURL: String { "https://github.com/\(owner)/\(repository).git" }

    public var shown: String {
        var text = "github.com/\(owner)/\(repository)"
        if let ref { text += "/tree/\(ref)" }
        if let subdirectory { text += "/\(subdirectory)" }
        return text
    }

    public var isRepositoryRoot: Bool { ref == nil && subdirectory == nil }

    public enum Problem: Error, Equatable, Sendable {
        case notAURL
        case notGitHub(String)
        case notARepository
    }

    public static func parse(_ raw: String) throws(Problem) -> PluginSource {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.port == nil
        else { throw .notAURL }
        guard hosts.contains(host) else { throw .notGitHub(host) }

        var parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { throw .notARepository }
        let owner = parts.removeFirst()
        var repository = parts.removeFirst()
        if repository.lowercased().hasSuffix(".git") { repository = String(repository.dropLast(4)) }
        guard isName(owner), isName(repository) else { throw .notARepository }

        guard !parts.isEmpty else { return PluginSource(owner: owner, repository: repository) }
        guard parts.count >= 2, parts[0] == "tree" else { throw .notARepository }
        let ref = parts[1]
        let rest = parts.dropFirst(2)
        guard isRef(ref), rest.allSatisfy(isFolder) else { throw .notARepository }
        return PluginSource(
            owner: owner, repository: repository, ref: ref,
            subdirectory: rest.isEmpty ? nil : rest.joined(separator: "/")
        )
    }

    static func isName(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".." && part.count <= 100
            && part.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }

    static func isRef(_ part: String) -> Bool {
        isName(part) && !part.hasPrefix("-") && !part.contains("..")
    }

    static func isFolder(_ part: String) -> Bool {
        isName(part) && !part.hasPrefix(".")
    }
}
