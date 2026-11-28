import Foundation

public struct InstalledPlugin: Sendable, Hashable {
    public let key: String
    public let version: String?
    public let source: String?
    public let isEnabled: Bool

    public init(key: String, version: String?, source: String?, isEnabled: Bool) {
        self.key = key
        self.version = version
        self.source = source
        self.isEnabled = isEnabled
    }
}

public struct SkillLibraryRow: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case skill
        case command
        case prompt
        case plugin
    }

    public let name: String
    public let detail: String
    public let kind: Kind
    public let scope: SlashCommand.Scope
    public let harnesses: Set<AgentKind>
    public let path: String
    public let plugin: InstalledPlugin?

    public var id: String { kind == .plugin ? "plugin:" + (plugin?.key ?? name) : path }

    public init(
        name: String, detail: String, kind: Kind, scope: SlashCommand.Scope, harnesses: Set<AgentKind>,
        path: String, plugin: InstalledPlugin? = nil
    ) {
        self.name = name
        self.detail = detail
        self.kind = kind
        self.scope = scope
        self.harnesses = harnesses
        self.path = path
        self.plugin = plugin
    }
}

public enum SkillLibrary {
    public static func rows(home: String, project: String?, claudeHome: String? = nil) -> [SkillLibraryRow] {
        let claudeRoot = claudeHome ?? "\(home)/.claude"
        var roots = SlashCommandRoots.user(home: home, claudeRoot: claudeRoot, codexRoot: "\(home)/.codex", codexOnDisk: true)
        if let project { roots += SlashCommandRoots.project(project, codexOnDisk: true) }

        var found = plugins(claudeRoot: claudeRoot, project: project)
        found += SlashCommandIndex.pluginEntries(claudeRoot: claudeRoot, project: project).map { row($0, layout: nil) }
        for root in roots {
            found += SlashCommandIndex.read(root).map { row($0, layout: root.layout) }
        }
        var seen: Set<String> = []
        return found.filter { seen.insert($0.id).inserted }
    }

    static func row(_ command: SlashCommand, layout: SlashCommandRoot.Layout?) -> SkillLibraryRow {
        let kind: SkillLibraryRow.Kind = switch (command.kind, layout) {
        case (_, .prompts): .prompt
        case (.skill, _): .skill
        case (.command, _): .command
        }
        return SkillLibraryRow(
            name: command.name, detail: command.detail, kind: kind, scope: command.scope,
            harnesses: command.harnesses, path: command.path ?? ""
        )
    }

    static func plugins(claudeRoot: String, project: String?) -> [SkillLibraryRow] {
        let enabled = SlashCommandIndex.enabledPluginKeys(claudeRoot: claudeRoot, project: project)
        let marketplaces = SlashCommandIndex.json(at: "\(claudeRoot)/plugins/known_marketplaces.json") ?? [:]
        let installed = SlashCommandIndex.json(at: "\(claudeRoot)/plugins/installed_plugins.json")?["plugins"] as? [String: Any] ?? [:]
        return installed.keys.sorted().compactMap { key in
            guard let install = (installed[key] as? [[String: Any]])?.first,
                  let path = install["installPath"] as? String else { return nil }
            let marketplace = key.split(separator: "@").dropFirst().joined(separator: "@")
            let source = (marketplaces[marketplace] as? [String: Any])?["source"] as? [String: Any]
            let manifest = SlashCommandIndex.json(at: "\(path)/.claude-plugin/plugin.json")
            let name = String(key.prefix { $0 != "@" })
            return SkillLibraryRow(
                name: name,
                detail: SlashCommandIndex.clean(manifest?["description"] as? String ?? ""),
                kind: .plugin, scope: .plugin(name), harnesses: [.claudeCode], path: path,
                plugin: InstalledPlugin(
                    key: key,
                    version: install["version"] as? String ?? manifest?["version"] as? String,
                    source: source?["url"] as? String ?? source?["repo"] as? String ?? source?["path"] as? String ?? marketplace,
                    isEnabled: enabled.contains(key)
                )
            )
        }
    }

    public static func matching(_ rows: [SkillLibraryRow], harness: AgentKind?, search: String) -> [SkillLibraryRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rows.filter { row in
            (harness.map { row.harnesses.contains($0) } ?? true)
                && (query.isEmpty || row.name.lowercased().contains(query) || row.detail.lowercased().contains(query))
        }
    }

    public static func harnesses(in rows: [SkillLibraryRow]) -> [AgentKind] {
        let present = rows.reduce(into: Set<AgentKind>()) { $0.formUnion($1.harnesses) }
        return AgentKind.allCases.filter(present.contains)
    }

    public static func harnessLine(_ harnesses: Set<AgentKind>) -> String {
        AgentKind.allCases.filter(harnesses.contains).map(\.label).joined(separator: ", ")
    }

    public static func scopeLabel(_ scope: SlashCommand.Scope) -> String {
        switch scope {
        case .builtIn: "built in"
        case .user: "user"
        case .project: "project"
        case .plugin(let name): "plugin \(name)"
        case .advertised: "advertised"
        }
    }
}
