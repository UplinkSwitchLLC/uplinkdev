import Foundation

public enum WorkspaceReferenceProvider: String, Sendable, Hashable, Codable, CaseIterable {
    case github
    case gitlab
    case bitbucket
    case jira
    case linear

    public var displayName: String {
        switch self {
        case .github: "GitHub"
        case .gitlab: "GitLab"
        case .bitbucket: "Bitbucket"
        case .jira: "Jira"
        case .linear: "Linear"
        }
    }

    public var usesKeys: Bool { self == .jira || self == .linear }
}

public enum WorkspaceReferenceKind: String, Sendable, Hashable, Codable, CaseIterable {
    case issue
    case pullRequest
    case mergeRequest

    public var noun: String {
        switch self {
        case .issue: "issue"
        case .pullRequest: "pull request"
        case .mergeRequest: "merge request"
        }
    }
}

public enum WorkspaceReferenceAuthor: String, Sendable, Hashable, Codable, CaseIterable {
    case owner
    case agent
    case branch
}

public struct WorkspaceReferenceIdentity: Sendable, Hashable {
    public let provider: WorkspaceReferenceProvider
    public let kind: WorkspaceReferenceKind
    public let host: String
    public let path: String
    public let number: Int?
    public let key: String?
}

public struct WorkspaceReference: Sendable, Hashable, Codable {
    public static let maximumPerWorkspace = 50
    public static let maximumURLLength = 2_000

    public var provider: WorkspaceReferenceProvider
    public var kind: WorkspaceReferenceKind
    public var host: String
    public var path: String
    public var number: Int?
    public var key: String?
    public var url: String?
    public var addedAt: Date?
    public var addedBy: WorkspaceReferenceAuthor

    public init(
        provider: WorkspaceReferenceProvider,
        kind: WorkspaceReferenceKind,
        host: String,
        path: String,
        number: Int? = nil,
        key: String? = nil,
        url: String? = nil,
        addedAt: Date? = nil,
        addedBy: WorkspaceReferenceAuthor = .owner
    ) {
        self.provider = provider
        self.kind = kind
        self.host = host
        self.path = path
        self.number = number
        self.key = key
        self.url = url
        self.addedAt = addedAt
        self.addedBy = addedBy
    }

    public var identity: WorkspaceReferenceIdentity {
        if provider.usesKeys {
            return WorkspaceReferenceIdentity(
                provider: provider, kind: kind, host: "", path: "", number: nil, key: key?.uppercased()
            )
        }
        return WorkspaceReferenceIdentity(
            provider: provider, kind: kind, host: host.lowercased(), path: path.lowercased(), number: number, key: nil
        )
    }

    public func isSame(as other: WorkspaceReference) -> Bool {
        identity == other.identity
    }

    public var label: String {
        if let key { return key }
        let mark = provider == .gitlab && kind == .mergeRequest ? "!" : "#"
        return path + mark + String(number ?? 0)
    }

    public var jiraKey: String? {
        provider == .jira ? key : nil
    }

    public var link: URL? {
        url.flatMap(URL.init(string:))
    }

    public var summary: String {
        "\(provider.displayName) \(kind.noun) \(label)"
    }

    public var isBareKey: Bool { provider == .jira && host.isEmpty }

    public func resolved(jiraSite: String?) -> WorkspaceReference {
        guard isBareKey, let key else { return self }
        var copy = self
        copy.url = jiraSite.flatMap(WorkspaceReferenceSite.normalised).map { "https://\($0)/browse/\(key)" }
        return copy
    }

    func by(_ author: WorkspaceReferenceAuthor, at date: Date?) -> WorkspaceReference {
        var copy = self
        copy.addedBy = author
        copy.addedAt = date
        if isBareKey { copy.url = nil }
        return copy
    }
}
