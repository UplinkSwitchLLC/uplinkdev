import Foundation

public enum WorkspaceSetupSummary {
    public static func lines(
        store: Store,
        environment: WorkspaceSetupEnvironment = .offline(userHome: FileManager.default.homeDirectoryForCurrentUser)
    ) async throws -> [String] {
        var lines: [String] = []
        let active = try await store.activeProfileID()
        let repos = try await store.repos()
        for profile in try await store.profiles() {
            let mine = repos.filter { $0.profileID == profile.id }
            let shown = mine.filter { !$0.hidden }.map(\.name)
            let hidden = mine.filter(\.hidden).map(\.name)
            let mark = profile.id == active ? " (active)" : ""
            lines.append("Profile \(profile.sortOrder + 1): \(profile.name)\(mark), \(Counted.of(mine.count, "project"))")
            if !shown.isEmpty { lines.append("  Shown: " + shown.joined(separator: ", ")) }
            if !hidden.isEmpty { lines.append("  Hidden: " + hidden.joined(separator: ", ")) }
        }
        let hub = await MCPHub.load(from: store)
        lines.append("MCP servers: \(hub.servers.count)")
        for server in hub.servers {
            let state = server.isEnabled ? "on everywhere" : "off unless a workspace turns it on"
            let problems = hub.problems(with: server)
            let issue = problems.isEmpty ? "" : ", not handed to agents: " + problems.joined(separator: " ")
            lines.append("  \(server.name) (\(server.transport.kind.rawValue), \(state))\(issue)")
        }
        let claude = await ClaudeLaunchSettings.load(from: store)
        let off = claude.plugins.filter { !$0.value }.keys.sorted()
        let on = claude.plugins.filter(\.value).keys.sorted()
        lines.append("Claude Code launch settings: \(Counted.of(off.count, "plugin")) off, \(Counted.of(on.count, "plugin")) on, "
            + "\(Counted.of(claude.disabledSkills.count, "skill")) off, \(Counted.of(claude.deniedMCPServers.count, "MCP server")) denied")
        if !off.isEmpty { lines.append("  Plugins off: " + off.joined(separator: ", ")) }
        if !on.isEmpty { lines.append("  Plugins on: " + on.joined(separator: ", ")) }
        if !claude.disabledSkills.isEmpty { lines.append("  Skills off: " + claude.disabledSkills.joined(separator: ", ")) }
        if !claude.deniedMCPServers.isEmpty { lines.append("  MCP servers denied: " + claude.deniedMCPServers.joined(separator: ", ")) }
        let presets = await ModelPresetList.load(from: store)
        lines.append("Launch presets: \(presets.presets.count)")
        for preset in presets.presets {
            let mark = preset.id == presets.defaultID ? " (default)" : ""
            let servers = preset.mcpServers.map { ids in
                ids.compactMap { id in hub.server(id: id)?.name }.joined(separator: ", ")
            } ?? "the hub's"
            let skills = preset.skills?.joined(separator: ", ") ?? "none"
            lines.append("  \(preset.name)\(mark): \(preset.backend.rawValue), \(preset.model), \(preset.effort), "
                + "\(preset.permissionMode.rawValue), MCP servers \(servers), skills \(skills)")
        }
        let defaults = await AppDefaults.load(from: store)
        lines.append("New chats: \(defaults.backend.rawValue), \(defaults.model), \(defaults.effort), \(defaults.permissionMode.rawValue)")
        let prompt = await NativeSystemPrompt.stored(in: store)
        let custom = prompt == NativeSystemPrompt.defaultText ? "the default" : "custom, \(prompt.count) characters"
        lines.append("UplinkDev Agent prompt: \(custom)")
        lines += try await accountLines(store: store, environment: environment)
        lines += try await poolLines(store: store)
        lines += await gatewayLines(store: store, environment: environment)
        return lines
    }
}
