import Foundation

public struct CatalogueRefusal: Error, Equatable, Sendable {
    public let sentence: String

    public init(_ sentence: String) {
        self.sentence = sentence
    }
}

public struct CataloguePluginAdd: Sendable {
    public struct Choice: Sendable, Hashable {
        public var plugin: String?
        public var installsIntoClaude: Bool
        public var shares: Bool

        public init(plugin: String? = nil, installsIntoClaude: Bool, shares: Bool) {
            self.plugin = plugin
            self.installsIntoClaude = installsIntoClaude
            self.shares = shares
        }
    }

    public let fetch: PluginFetch
    public let importer: PluginImport
    public let account: AgentAccountHome?

    public init(fetch: PluginFetch, importer: PluginImport, account: AgentAccountHome?) {
        self.fetch = fetch
        self.importer = importer
        self.account = account
    }

    public static func live(store: Store) -> CataloguePluginAdd {
        let environment = Shell.environment()
        let fetch = PluginFetch(
            supportDirectory: (store.path as NSString).deletingLastPathComponent,
            path: environment["PATH"] ?? "/usr/bin:/bin"
        )
        return CataloguePluginAdd(
            fetch: fetch,
            importer: PluginImport(
                share: PluginShare(home: NSHomeDirectory(), secrets: .keychain()),
                claude: ClaudePluginInstall(cwd: fetch.scratchRoot, base: environment)
            ),
            account: AgentAccountHome.defaultHome(for: .claudeCode, home: URL(filePath: NSHomeDirectory()))
        )
    }

    public func preview(_ entry: CataloguePlugin) async -> Result<JSONValue, CatalogueRefusal> {
        switch await fetch.fetch(entry.link) {
        case .failure(let failure):
            return .failure(CatalogueRefusal(SkillsWording.problem(failure)))
        case .success(let fetched):
            defer { fetch.discard(fetched.scratch) }
            return .success(Self.preview(entry, fetched.archive))
        }
    }

    public func install(_ entry: CataloguePlugin, _ choice: Choice, store: Store) async -> Result<PluginImportReport, CatalogueRefusal> {
        guard choice.installsIntoClaude || choice.shares else { return .failure(CatalogueRefusal(CatalogueWording.pluginNothingChosen)) }
        let fetched: PluginFetched
        switch await fetch.fetch(entry.link) {
        case .failure(let failure): return .failure(CatalogueRefusal(SkillsWording.problem(failure)))
        case .success(let found): fetched = found
        }
        defer { fetch.discard(fetched.scratch) }
        let names = fetched.archive.plugins.map(\.name)
        let plugin: String
        if let wanted = choice.plugin {
            guard names.contains(wanted) else { return .failure(CatalogueRefusal(CatalogueWording.pluginNotListed(wanted, names))) }
            plugin = wanted
        } else {
            guard names.count == 1, let only = names.first else { return .failure(CatalogueRefusal(CatalogueWording.pluginChoose(names))) }
            plugin = only
        }
        let before = await MCPHub.load(from: store)
        let (report, record, after) = await importer.perform(
            PluginImportChoice(plugin: plugin, installsIntoClaude: choice.installsIntoClaude, account: account, shares: choice.shares),
            from: fetched, hub: before
        )
        let added = after.servers.filter { before.server(id: $0.id) == nil }
        do {
            if !added.isEmpty {
                _ = try await store.updateSetting(MCPHub.key) { raw in
                    var hub = MCPHub.decode(raw)
                    for server in added {
                        var named = server
                        named.name = MCPServerImport.freeName(for: server.name, in: hub)
                        hub.save(named)
                    }
                    return hub.encoded()
                }
            }
            if let record {
                _ = try await store.updateSetting(SkillImportManifest.key) { raw in
                    var manifest = SkillImportManifest.decode(raw)
                    manifest.save(record)
                    return manifest.encoded()
                }
            }
        } catch {
            return .failure(CatalogueRefusal(SkillsWording.notSaved))
        }
        return .success(report)
    }

    static func preview(_ entry: CataloguePlugin, _ archive: PluginArchive) -> JSONValue {
        .object([
            "id": .string(entry.id.rawValue),
            "link": .string(entry.link),
            "marketplace": archive.marketplaceName.map(JSONValue.string) ?? .null,
            "plugins": .array(archive.plugins.map { plugin in
                .object([
                    "name": .string(plugin.name),
                    "description": .string(plugin.detail),
                    "skills": .array(plugin.skills.map { .string($0.name) }),
                    "commands": .array(plugin.commands.map { .string($0.name) }),
                    "agents": .array(plugin.agents.map { .string($0.name) }),
                    "hooks": .array(plugin.hooks.map { hook in
                        .object([
                            "event": .string(hook.event),
                            "command": .string(hook.command),
                            "runs_on_this_mac": .bool(hook.runsOnThisMac),
                        ])
                    }),
                    "mcp_servers": .array(plugin.mcpServers.map { .string("\($0.name): \($0.transport.target)") }),
                ])
            }),
        ])
    }
}
