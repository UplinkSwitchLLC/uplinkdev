import Foundation

public enum LaunchPresetEditorWording {
    public static let pageTitle = "Launch Presets"
    public static let account = "Account"
    public static let projectAccount = "The project's account"
    public static let pool = "Let the account pool pick"
    public static let accountFootnote = "Claude Code only. A project with an account of its own keeps it."
    public static let mcpServers = "MCP servers"
    public static let mcpDefault = "The workspace default"
    public static let mcpChosen = "Only the ones ticked"
    public static let noServers = "The hub has no servers. Add them in Settings, MCP Servers."
    public static let skills = "Skills"
    public static let skillSearch = "Search skills"
    public static let noSkills = "No skills or commands for this agent."
    public static let skillsFootnote = "The first prompt asks the agent to use these, on a line of its own you can read in the chat."
    public static let baseBranch = "Base branch"
    public static let baseBranchPlaceholder = "The project's default branch"
    public static let baseBranchFootnote = "A project without this branch starts from its default, and the launcher says so."
    public static let count = "Parallel worktrees"

    public static func countValue(_ count: Int) -> String {
        count == 1 ? "1 worktree" : "\(count) worktrees"
    }

    public static func skillChoices(
        _ rows: [SkillLibraryRow], for kind: AgentKind, matching query: String, keeping chosen: [String]
    ) -> [SkillLibraryRow] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        var seen: Set<String> = []
        return rows
            .filter { $0.kind != .plugin && $0.harnesses.contains(kind) }
            .filter { needle.isEmpty || chosen.contains($0.name) || FuzzyMatch.hit($0.name, query: needle) != nil }
            .filter { seen.insert($0.name).inserted }
            .sorted { lhs, rhs in
                let left = chosen.contains(lhs.name)
                let right = chosen.contains(rhs.name)
                return left == right ? lhs.name < rhs.name : left
            }
    }

    public static func toggling(_ name: String, in skills: [String]) -> [String] {
        skills.contains(name) ? skills.filter { $0 != name } : skills + [name]
    }

    public static func toggling(_ server: MCPServerID, in servers: [MCPServerID]) -> [MCPServerID] {
        servers.contains(server) ? servers.filter { $0 != server } : servers + [server]
    }
}
