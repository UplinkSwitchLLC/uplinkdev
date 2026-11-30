import Foundation

public struct WorkspaceSetup: Codable, Sendable, Equatable {
    public struct ProfileEntry: Codable, Sendable, Equatable {
        public var profile: String
        public var colour: String?
        public var symbol: String?
        public var projects: [String]
        public var hidden: [String]?

        public init(profile: String, colour: String? = nil, symbol: String? = nil, projects: [String], hidden: [String]? = nil) {
            self.profile = profile
            self.colour = colour
            self.symbol = symbol
            self.projects = projects
            self.hidden = hidden
        }
    }

    public struct Server: Codable, Sendable, Equatable {
        public var name: String
        public var command: String?
        public var args: [String]?
        public var env: [String: String]?
        public var url: String?
        public var headers: [String: String]?
        public var type: MCPTransportKind?
        public var enabled: Bool?

        public init(
            name: String, command: String? = nil, args: [String]? = nil, env: [String: String]? = nil,
            url: String? = nil, headers: [String: String]? = nil, type: MCPTransportKind? = nil, enabled: Bool? = nil
        ) {
            self.name = name
            self.command = command
            self.args = args
            self.env = env
            self.url = url
            self.headers = headers
            self.type = type
            self.enabled = enabled
        }

        public var transport: MCPServerDefinition.Transport? {
            if let command, !command.isEmpty, url == nil {
                guard type == nil || type == .stdio, headers == nil else { return nil }
                return .stdio(command: command, arguments: args ?? [], environment: env ?? [:])
            }
            guard let url, !url.isEmpty, command == nil, type != .stdio, args == nil, env == nil else { return nil }
            return type == .sse ? .sse(url: url, headers: headers ?? [:]) : .http(url: url, headers: headers ?? [:])
        }

        public var literalSecrets: [String] {
            guard let transport else { return [] }
            var found = transport.values.compactMap { key, value in
                MCPServerImport.looksSecret(key, in: transport.kind) && MCPServerImport.isMovable(value) ? key : nil
            }.sorted()
            let arguments = args ?? []
            for (index, argument) in arguments.enumerated() where argument.hasPrefix("-") {
                let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                let name = parts.first ?? argument
                guard MCPServerImport.looksSecret(name.trimmingCharacters(in: CharacterSet(charactersIn: "-")), in: .stdio) else {
                    continue
                }
                if parts.count == 2 {
                    if MCPServerImport.isMovable(parts[1]) { found.append("the argument " + name) }
                } else if arguments.indices.contains(index + 1) {
                    let next = arguments[index + 1]
                    if MCPServerImport.isMovable(next), !next.hasPrefix("-") { found.append("the argument " + name) }
                }
            }
            if let url {
                if let parts = URLComponents(string: url) {
                    if parts.password != nil || parts.user != nil { found.append("a user or password in the url") }
                    for item in parts.queryItems ?? [] where MCPServerImport.looksSecret(item.name, in: .stdio) {
                        found.append("the url parameter " + item.name)
                    }
                } else {
                    found.append("a url that cannot be read")
                }
            }
            return found
        }
    }

    public struct Preset: Codable, Sendable, Equatable {
        public var name: String
        public var backend: AgentKind
        public var model: String
        public var effort: String
        public var permissionMode: PermissionMode
        public var outputStyle: String?
        public var mcpServers: [String]?
        public var skills: [String]?
        public var baseBranch: String?
        public var count: Int?

        public init(
            name: String, backend: AgentKind, model: String, effort: String, permissionMode: PermissionMode,
            outputStyle: String? = nil, mcpServers: [String]? = nil, skills: [String]? = nil,
            baseBranch: String? = nil, count: Int? = nil
        ) {
            self.name = name
            self.backend = backend
            self.model = model
            self.effort = effort
            self.permissionMode = permissionMode
            self.outputStyle = outputStyle
            self.mcpServers = mcpServers
            self.skills = skills
            self.baseBranch = baseBranch
            self.count = count
        }
    }

    public struct Defaults: Codable, Sendable, Equatable {
        public var backend: AgentKind?
        public var model: String?
        public var effort: String?
        public var permissionMode: PermissionMode?

        public init(backend: AgentKind? = nil, model: String? = nil, effort: String? = nil, permissionMode: PermissionMode? = nil) {
            self.backend = backend
            self.model = model
            self.effort = effort
            self.permissionMode = permissionMode
        }
    }

    public var profiles: [ProfileEntry]
    public var removeProfiles: [String]?
    public var activeProfile: String?
    public var mcpServers: [Server]?
    public var claudeCode: ClaudeLaunchSettings?
    public var presets: [Preset]?
    public var defaultPreset: String?
    public var defaults: Defaults?
    public var nativeSystemPrompt: String?
    public var claudeAccounts: [ClaudeAccount]?
    public var claudePool: ClaudePool?
    public var gateway: Gateway?

    public init(
        profiles: [ProfileEntry], removeProfiles: [String]? = nil, activeProfile: String? = nil,
        mcpServers: [Server]? = nil, claudeCode: ClaudeLaunchSettings? = nil, presets: [Preset]? = nil,
        defaultPreset: String? = nil, defaults: Defaults? = nil, nativeSystemPrompt: String? = nil,
        claudeAccounts: [ClaudeAccount]? = nil, claudePool: ClaudePool? = nil, gateway: Gateway? = nil
    ) {
        self.profiles = profiles
        self.removeProfiles = removeProfiles
        self.activeProfile = activeProfile
        self.mcpServers = mcpServers
        self.claudeCode = claudeCode
        self.presets = presets
        self.defaultPreset = defaultPreset
        self.defaults = defaults
        self.nativeSystemPrompt = nativeSystemPrompt
        self.claudeAccounts = claudeAccounts
        self.claudePool = claudePool
        self.gateway = gateway
    }

    public static func read(_ data: Data) throws -> WorkspaceSetup {
        try JSONDecoder().decode(WorkspaceSetup.self, from: data)
    }

    public var problems: [String] {
        var problems: [String] = []
        var seen = Set<String>()
        for entry in profiles {
            let folded = entry.profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if folded.isEmpty { problems.append("A profile has no name.") }
            if !seen.insert(folded).inserted { problems.append("The profile \(entry.profile) is listed twice.") }
        }
        let removed = Set((removeProfiles ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        for name in removeProfiles ?? [] where seen.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            problems.append("The profile \(name) is both kept and removed.")
        }
        if let active = activeProfile, removed.contains(active.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            problems.append("The active profile \(active) is also one the file removes.")
        }
        var paths = Set<String>()
        for path in profiles.flatMap({ $0.projects + ($0.hidden ?? []) }) {
            let expanded = ((path as NSString).expandingTildeInPath as NSString).standardizingPath
            if !paths.insert(expanded).inserted { problems.append("The project \(path) is listed more than once.") }
        }
        var serverSeen = Set<String>()
        for server in mcpServers ?? [] {
            if !serverSeen.insert(MCPHub.folded(server.name)).inserted {
                problems.append("The MCP server \(server.name) is listed twice.")
            }
            guard server.transport != nil else {
                problems.append(
                    "The MCP server \(server.name) needs either a command or a url, with the fields of that kind only."
                )
                continue
            }
            for secret in server.literalSecrets {
                problems.append(
                    "The MCP server \(server.name) carries \(secret) as a value. Write it as keychain:<reference>, "
                        + "or let the command read its own credential."
                )
            }
        }
        var presetSeen = Set<String>()
        for preset in presets ?? [] where !presetSeen.insert(preset.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).inserted {
            problems.append("The preset \(preset.name) is listed twice.")
        }
        let serverNames = Set((mcpServers ?? []).map { MCPHub.folded($0.name) })
        for preset in presets ?? [] {
            for name in preset.mcpServers ?? [] where !serverNames.contains(MCPHub.folded(name)) {
                problems.append("The preset \(preset.name) names the MCP server \(name), which the file does not list.")
            }
        }
        if let wanted = defaultPreset,
           !(presets ?? []).contains(where: { WorkspaceSetupApplier.matches($0.name, wanted) }) {
            problems.append("The default preset \(wanted) is not among the presets.")
        }
        return problems + accountProblems + gatewayProblems
    }
}

public struct WorkspaceSetupReport: Sendable, Equatable {
    public struct Refusal: Sendable, Equatable {
        public var path: String
        public var reason: String
    }

    public var profilesCreated: [String] = []
    public var profilesRemoved: [String] = []
    public var added: [String] = []
    public var moved: [String] = []
    public var shown: [String] = []
    public var hidden: [String] = []
    public var removed: [String] = []
    public var refused: [Refusal] = []
    public var serversSaved: [String] = []
    public var presetsSaved: [String] = []
    public var accounts: [String] = []
    public var pool: [String] = []
    public var gateway: [String] = []
    public var gatewayRemarks: [String] = []
    public var notes: [String] = []

    public static let unchanged = "Nothing changed: the workspace already matches the file."

    public var changedNothing: Bool {
        profilesCreated.isEmpty && profilesRemoved.isEmpty && added.isEmpty && moved.isEmpty && shown.isEmpty
            && hidden.isEmpty && removed.isEmpty && serversSaved.isEmpty && presetsSaved.isEmpty
            && accounts.isEmpty && pool.isEmpty && gateway.isEmpty && notes.isEmpty
    }

    public var lines: [String] {
        var lines: [String] = []
        if !profilesCreated.isEmpty { lines.append("Profiles created: " + profilesCreated.joined(separator: ", ")) }
        if !profilesRemoved.isEmpty { lines.append("Profiles removed: " + profilesRemoved.joined(separator: ", ")) }
        lines.append("Projects added: \(added.count)")
        lines += added.map { "  + " + $0 }
        lines += moved.map { "  Moved to its profile: " + $0 }
        lines += shown.map { "  Shown again: " + $0 }
        lines += hidden.map { "  Hidden: " + $0 }
        lines += removed.map { "  Removed from UplinkDev, left on disk: " + $0 }
        lines += refused.map { "  Not done: \($0.path) (\($0.reason))" }
        if !serversSaved.isEmpty { lines.append("MCP servers written: " + serversSaved.joined(separator: ", ")) }
        if !presetsSaved.isEmpty { lines.append("Presets written: " + presetsSaved.joined(separator: ", ")) }
        if !accounts.isEmpty { lines.append("Claude accounts linked:") }
        lines += accounts.map { "  + " + $0 }
        if !pool.isEmpty { lines.append("Claude account pool written:") }
        lines += pool.map { "  " + $0 }
        if !gateway.isEmpty || !gatewayRemarks.isEmpty { lines.append("Gateway:") }
        lines += (gateway + gatewayRemarks).map { "  " + $0 }
        lines += notes
        if changedNothing { lines.append(Self.unchanged) }
        return lines
    }
}
