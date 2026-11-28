import Foundation

public enum LaunchPresetSummary {
    public static let separator = " \u{00B7} "

    public static let approvalTitle = "Approval policy"

    public static func footer(_ plan: LaunchPlan, accountName: String? = nil) -> String {
        let preset = plan.preset
        var parts = [
            "\(LaunchWording.worktrees(plan.orders.count)) in \(plan.repo.name) from \(plan.base)",
            preset.backend.label,
            preset.model.isEmpty ? "agent default model" : preset.model,
        ]
        if !ComposerEffort.isUnset(preset.effort) { parts.append(preset.effort) }
        parts.append(LaunchWording.servers(plan.mcpServerCount))
        if !preset.launchSkills.isEmpty { parts.append(LaunchWording.skills(preset.launchSkills.count)) }
        if let accountName, plan.orders.first?.account != nil { parts.append(accountName) }
        return parts.joined(separator: ", ")
    }

    public static func row(
        _ preset: ModelPreset,
        modelLabel: String,
        effortLabel: String,
        accountName: String? = nil
    ) -> String {
        var parts = [
            preset.backend.label,
            modelLabel,
            effortLabel,
            preset.permissionMode.label(on: preset.backend),
        ]
        if preset.parallelCount > 1 { parts.append("\u{00D7}\(preset.parallelCount)") }
        if let base = preset.launchBaseBranch { parts.append("from \(base)") }
        if let servers = preset.mcpServers {
            parts.append(servers.isEmpty ? "no MCP servers" : LaunchWording.servers(servers.count))
        }
        if !preset.launchSkills.isEmpty { parts.append(LaunchWording.skills(preset.launchSkills.count)) }
        switch preset.launchAccount {
        case .pool: parts.append("account pool")
        case .named: parts.append(accountName ?? "a removed account")
        case nil: break
        }
        return parts.joined(separator: separator)
    }
}
