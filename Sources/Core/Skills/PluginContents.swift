import Foundation

public struct PluginPart: Sendable, Hashable, Identifiable {
    public let name: String
    public let detail: String
    public let path: String

    public var id: String { path }

    public init(name: String, detail: String, path: String) {
        self.name = name
        self.detail = detail
        self.path = path
    }
}

public struct PluginHook: Sendable, Hashable, Identifiable {
    public let event: String
    public let matcher: String?
    public let type: String
    public let command: String
    public let file: String

    public var id: String { [file, event, matcher ?? "", type, command].joined(separator: "\u{0}") }

    public var runsOnThisMac: Bool { type == "command" }

    public init(event: String, matcher: String?, type: String, command: String, file: String) {
        self.event = event
        self.matcher = matcher
        self.type = type
        self.command = command
        self.file = file
    }
}

public struct PluginContents: Sendable, Hashable, Identifiable {
    public let name: String
    public let version: String?
    public let detail: String
    public let root: String
    public let skills: [PluginPart]
    public let commands: [PluginPart]
    public let agents: [PluginPart]
    public let hooks: [PluginHook]
    public let mcpServers: [MCPServerCandidate]

    public var id: String { root }

    public init(
        name: String, version: String?, detail: String, root: String, skills: [PluginPart] = [],
        commands: [PluginPart] = [], agents: [PluginPart] = [], hooks: [PluginHook] = [],
        mcpServers: [MCPServerCandidate] = []
    ) {
        self.name = name
        self.version = version
        self.detail = detail
        self.root = root
        self.skills = skills
        self.commands = commands
        self.agents = agents
        self.hooks = hooks
        self.mcpServers = mcpServers
    }

    public var runsCode: Bool { hooks.contains(where: \.runsOnThisMac) }
}

public struct MarketplaceListing: Sendable, Hashable, Identifiable {
    public let name: String
    public let detail: String
    public let contents: PluginContents?
    public let elsewhere: String?

    public var id: String { name }

    public init(name: String, detail: String, contents: PluginContents?, elsewhere: String? = nil) {
        self.name = name
        self.detail = detail
        self.contents = contents
        self.elsewhere = elsewhere
    }
}

public enum PluginArchive: Sendable, Hashable {
    case plugin(PluginContents)
    case marketplace(name: String, listings: [MarketplaceListing])
    case notAPlugin

    public var marketplaceName: String? {
        if case .marketplace(let name, _) = self { return name }
        return nil
    }

    public var plugins: [PluginContents] {
        switch self {
        case .plugin(let contents): [contents]
        case .marketplace(_, let listings): listings.compactMap(\.contents)
        case .notAPlugin: []
        }
    }
}
