import Foundation

public enum WorkspaceReferenceSite {
    public static let jiraSiteKey = "references.jiraSite"

    public static func normalised(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 253 else { return nil }
        let written = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: written),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              components.query == nil, components.fragment == nil,
              components.path.split(separator: "/").isEmpty,
              let host = components.host, !host.isEmpty,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return nil }
        return WorkspaceReferenceParser.canonicalHost(host) + (components.port.map { ":\($0)" } ?? "")
    }

    public static func load(from store: Store) async -> String? {
        (try? await store.setting(jiraSiteKey)).flatMap(normalised)
    }

    public static func save(_ text: String, to store: Store) async throws -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try await store.setSetting(jiraSiteKey, nil)
            return nil
        }
        guard let site = normalised(trimmed) else { throw WorkspaceReferenceSiteRefusal() }
        try await store.setSetting(jiraSiteKey, site)
        return site
    }
}

public struct WorkspaceReferenceSiteRefusal: Error, Sendable, Hashable, LocalizedError {
    public var errorDescription: String? {
        "A Jira site is a host name such as yourteam.atlassian.net, with no path, user name or password."
    }
}
