import Foundation

public struct LaunchExtras: Sendable, Equatable {
    public var prompt: String
    public var baseBranch: String?
    public var mcpSelection: MCPWorkspaceSelection?
    public var account: AgentAccountID?
    public var notes: [String]
}

extension LaunchPlan {
    public static func extras(
        of preset: ModelPreset, running agent: AgentKind, repo: Repo, prompt: String, facts: LaunchFacts
    ) -> LaunchExtras {
        var effective = preset
        if agent != preset.backend {
            effective.backend = agent
            effective.account = nil
        }
        var notes: [String] = []
        let branch = baseBranch(effective, repo: repo, facts: facts, notes: &notes)
        let selection = mcpSelection(effective, hub: facts.hub, notes: &notes)
        let account = accountInstruction(effective, facts: facts, notes: &notes)
        let skills = LaunchSkills.line(effective.launchSkills, for: agent, discovered: facts.discovered)
        if !skills.missing.isEmpty { notes.append(LaunchWording.missingSkills(skills.missing, on: agent)) }
        return LaunchExtras(
            prompt: LaunchSkills.prompt(prompt, skills: skills.text),
            baseBranch: branch.explicit,
            mcpSelection: selection,
            account: account,
            notes: notes
        )
    }
}
