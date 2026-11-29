import Foundation

public enum CatalogueCategory: String, CaseIterable, Codable, Sendable, Hashable {
    case knowledge
    case issues
    case codeHosting = "code-hosting"
    case documentation
    case browser
    case cloud
    case data

    public var label: String {
        switch self {
        case .knowledge: "Knowledge and notes"
        case .issues: "Issues and project management"
        case .codeHosting: "Code hosting"
        case .documentation: "Documentation"
        case .browser: "Browser and testing"
        case .cloud: "Cloud and infrastructure"
        case .data: "Data"
        }
    }
}

public struct CatalogueInput: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case text
        case secret
        case folder
        case file
    }

    public enum Passing: Sendable, Hashable {
        case environment(String)
        case argument
        case header(String, prefix: String)
    }

    public enum Suggestion: Sendable, Hashable {
        case obsidianVault
    }

    public let name: String
    public let label: String
    public let kind: Kind
    public let passing: Passing
    public let placeholder: String
    public let help: String
    public let isRequired: Bool
    public let suggestion: Suggestion?

    public init(
        _ name: String, label: String, kind: Kind, passing: Passing, placeholder: String, help: String,
        isRequired: Bool = true, suggestion: Suggestion? = nil
    ) {
        self.name = name
        self.label = label
        self.kind = kind
        self.passing = passing
        self.placeholder = placeholder
        self.help = help
        self.isRequired = isRequired
        self.suggestion = suggestion
    }

    public var isSecret: Bool { kind == .secret }

    public var passingLabel: String {
        switch passing {
        case .environment(let variable): "environment variable \(variable)"
        case .argument: "argument"
        case .header(let header, _): "header \(header)"
        }
    }
}

public enum CatalogueArgument: Sendable, Hashable {
    case text(String)
    case input(String)
}

public enum CatalogueLaunch: Sendable, Hashable {
    case stdio(command: String, arguments: [CatalogueArgument])
    case http(url: String)
    case sse(url: String)

    public var kind: MCPTransportKind {
        switch self {
        case .stdio: .stdio
        case .http: .http
        case .sse: .sse
        }
    }

    public var shown: String {
        switch self {
        case .stdio(let command, let arguments):
            ([command] + arguments.map { argument in
                switch argument {
                case .text(let text): text
                case .input(let name): "<\(name)>"
                }
            }).joined(separator: " ")
        case .http(let url), .sse(let url): url
        }
    }

    public var remoteURL: String? {
        switch self {
        case .stdio: nil
        case .http(let url), .sse(let url): url
        }
    }
}

public struct CatalogueServer: Sendable, Hashable, Identifiable {
    public let id: CatalogueEntryID
    public let name: String
    public let purpose: String
    public let category: CatalogueCategory
    public let launch: CatalogueLaunch
    public let inputs: [CatalogueInput]
    public let homepage: String
    public let verifiedAgainst: String
    public let note: String?

    public init(
        _ id: String, name: String, purpose: String, category: CatalogueCategory, launch: CatalogueLaunch,
        inputs: [CatalogueInput] = [], homepage: String, verifiedAgainst: String, note: String? = nil
    ) {
        self.id = CatalogueEntryID(id)
        self.name = name
        self.purpose = purpose
        self.category = category
        self.launch = launch
        self.inputs = inputs
        self.homepage = homepage
        self.verifiedAgainst = verifiedAgainst
        self.note = note
    }

    public var suits: [MCPHarness] {
        MCPHarness.allCases.filter { $0.refusal(of: launch.kind, advertised: true) == nil }
    }

    public var searchText: String {
        [id.rawValue, name, purpose, category.label, launch.shown].joined(separator: " ").lowercased()
    }
}

public struct CataloguePlugin: Sendable, Hashable, Identifiable {
    public let id: CatalogueEntryID
    public let name: String
    public let purpose: String
    public let link: String
    public let adds: String
    public let verifiedAgainst: String

    public init(_ id: String, name: String, purpose: String, link: String, adds: String, verifiedAgainst: String) {
        self.id = CatalogueEntryID(id)
        self.name = name
        self.purpose = purpose
        self.link = link
        self.adds = adds
        self.verifiedAgainst = verifiedAgainst
    }

    public var source: PluginSource? { try? PluginSource.parse(link) }

    public var searchText: String {
        [id.rawValue, name, purpose, adds, link].joined(separator: " ").lowercased()
    }
}
