import Foundation

public enum LaunchWording {
    public static func notInstalled(_ kind: AgentKind) -> String {
        "\(kind.label) is not installed on this Mac, so this preset cannot start it. Install it, or point Settings, Agents at it."
    }

    public static func gatewayOff(_ model: String) -> String {
        "This preset's model, \(model), goes through the gateway, and the gateway is off. Turn it on in Settings, Gateway."
    }

    public static func gatewayLacks(_ name: String) -> String {
        "The gateway has no model called \(name). Add it in Settings, Gateway, or choose another model for this preset."
    }

    public static func modelNotOffered(_ model: String, on kind: AgentKind) -> String {
        "\(kind.label) does not offer the model \(model). Choose one it lists in this preset."
    }

    public static func atMost(_ count: Int) -> String {
        "UplinkDev starts at most \(count) worktrees at once, so this starts \(count)."
    }

    public static func onlyRoomFor(_ count: Int) -> String {
        count == 1
            ? "Only one more workspace can start now, so this starts one."
            : "Only \(count) more workspaces can start now, so this starts \(count)."
    }

    public static let noRoom = "No more workspaces can start now."

    public static func noSuchBranch(_ branch: String, in repo: Repo, fallingBackTo fallback: String) -> String {
        "\(repo.name) has no branch called \(branch), so this starts from \(fallback)."
    }

    public static func removedServers(_ count: Int) -> String {
        count == 1
            ? "One MCP server this preset names has been removed from the hub, so it is left out."
            : "\(count) MCP servers this preset names have been removed from the hub, so they are left out."
    }

    public static func projectAccountWins(_ account: String) -> String {
        "This project runs Claude Code under \(account), its chosen account, so the preset's account is not used."
    }

    public static let poolIdle =
        "The account pool has fewer than two accounts or does not pick by itself, so each chat runs the project's account."

    public static let accountGone =
        "The account this preset names is no longer on this Mac, so each chat runs the project's account."

    public static func notInPool(_ name: String) -> String {
        "\(name) is not in the account pool, so each chat runs the project's account. Tick it under Settings, Agents, Claude Code, Account pool."
    }

    public static func missingSkills(_ names: [String], on kind: AgentKind) -> String {
        let list = names.joined(separator: ", ")
        return names.count == 1
            ? "\(kind.label) has no skill called \(list), so it is left out of the first prompt."
            : "\(kind.label) has no skills called \(list), so they are left out of the first prompt."
    }

    public static func noPreset(_ name: String, among names: [String]) -> String {
        guard !names.isEmpty else { return "There are no launch presets. Add one in Settings, Launch Presets." }
        return "There is no launch preset called \(name). The presets are: \(names.joined(separator: ", "))."
    }

    public static func worktrees(_ count: Int) -> String {
        count == 1 ? "1 worktree" : "\(count) worktrees"
    }

    public static func servers(_ count: Int) -> String {
        count == 1 ? "1 MCP server" : "\(count) MCP servers"
    }

    public static func skills(_ count: Int) -> String {
        count == 1 ? "1 skill" : "\(count) skills"
    }

    public static func failureTitle(started: Int, of total: Int) -> String {
        started == 0
            ? (total == 1 ? "The workspace could not start" : "None of the \(total) workspaces could start")
            : "\(started) of \(total) workspaces started"
    }

    public static func failures(_ reasons: [String]) -> String {
        reasons.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }
}
