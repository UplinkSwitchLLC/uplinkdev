import Foundation

public enum SkillsWording {
    public static let pageTitle = "Skills & Plugins"
    public static let libraryTitle = "Installed"
    public static let libraryFooter = "Every skill, slash command, prompt template and Claude Code plugin UplinkDev finds on this Mac and in the selected project, with the harnesses that read each one. Nothing here is changed from this list."
    public static let emptyLibrary = "Nothing found."
    public static let allHarnesses = "Every harness"
    public static let searchPrompt = "Search skills and commands"
    public static let importButton = "Import Plugin from GitHub\u{2026}"
    public static let importedTitle = "Imported from GitHub"
    public static let importedFooter = "What an import copied for the other harnesses, and the Claude Code plugin it installed. Uninstall removes exactly what the import added."
    public static let uninstall = "Uninstall"
    public static let notSaved = "UplinkDev could not save the list of imported plugins."

    public static let importTitle = "Import a Claude Code plugin"
    public static let linkPrompt = "https://github.com/owner/repository"
    public static let linkFooter = "A public GitHub repository, or a folder in one (/tree/<branch>/<folder>). It is cloned anonymously over https into UplinkDev's own folder, nothing is installed until you choose below, and the copy is deleted afterwards."
    public static let fetch = "Fetch"
    public static let fetching = "Fetching\u{2026}"
    public static let install = "Install"
    public static let installIntoClaude = "Install into Claude Code"
    public static let installIntoClaudeFooter = "Runs the claude plugin commands shown here, for the account you choose. Its hooks are installed with it, in Claude Code only."
    public static let share = "Share with the other harnesses"
    public static let shareFooter = "Copies the skills into ~/.agents/skills, where Pi, Kilo, OpenCode, Codex and the UplinkDev Agent read them, and adds the MCP servers to the MCP hub switched off. Hooks are never shared."
    public static let account = "Claude Code account"
    public static let hooksWarning = "Code that runs on this Mac. Claude Code runs each of these commands by itself, without asking, when the event named beside it happens."
    public static let noHooks = "No hooks."
    public static let serversNote = "Added to the MCP hub switched off; turn each on in MCP Servers. Secret looking values go to the keychain."
    public static let singlePlugin = "Claude Code installs a plugin from a marketplace, and this repository is a single plugin with no .claude-plugin/marketplace.json. Load it for one session with the commands below."
    public static let notTheRoot = "Claude Code adds a marketplace from the root of a repository's default branch, and this link names a branch or a folder. Install it by hand with the commands below."
    public static let notAPlugin = "That repository holds no .claude-plugin/plugin.json and no .claude-plugin/marketplace.json, so it is not a Claude Code plugin."
    public static let elsewhere = "Its files live in another repository, so UplinkDev cannot show what it contains and will not install it from here."

    public static func problem(_ failure: PluginFetchFailure) -> String {
        switch failure {
        case .badLink(.notAURL): "That is not an https link."
        case .badLink(.notGitHub(let host)): "Only github.com links can be imported, and that one is on \(host)."
        case .badLink(.notARepository): "That link does not name a repository, or a branch and folder in one."
        case .cloneFailed(let said): "The repository could not be cloned. It may be private or missing; UplinkDev only clones public repositories, without signing in. git said: \(firstLines(said))"
        case .tooLarge(let bytes): "The repository is \(bytes / 1_048_576) MB, over the \(PluginFetch.sizeLimit / 1_048_576) MB an import may be."
        case .missingFolder(let folder): "The repository has no folder \(folder)."
        case .notAPlugin: notAPlugin
        case .noScratch: "UplinkDev could not make a folder to clone into."
        }
    }

    public static func stepFailed(_ command: String, said: String) -> String {
        "\(command) failed: \(firstLines(said))"
    }

    public static func copied(_ count: Int) -> String {
        count == 1 ? "Copied 1 skill into ~/.agents/skills." : "Copied \(count) skills into ~/.agents/skills."
    }

    public static func keptExisting(_ paths: [String]) -> String {
        "Left alone because a skill of that name is already there: " + paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") + "."
    }

    public static func refused(_ names: [String]) -> String {
        "Not copied, because the folder holds a symbolic link or could not be written: " + names.joined(separator: ", ") + "."
    }

    public static func addedServers(_ names: [String]) -> String {
        "Added to the MCP hub, switched off: " + names.joined(separator: ", ") + "."
    }

    public static func skippedServers(_ names: [String]) -> String {
        "Not added, because they run from the plugin's own files, which only Claude Code keeps: " + names.joined(separator: ", ") + "."
    }

    public static func installed(_ plugin: String) -> String { "Installed \(plugin) into Claude Code." }

    public static func uninstallCommand(_ plugin: String) -> String {
        ClaudePluginInstall.shown(ClaudePluginInstall.uninstall(plugin))
    }

    public static let removeShared = "Remove what was shared"
    public static let removeEverywhere = "Remove it, and uninstall from Claude Code"

    public static func summary(_ record: SkillImportRecord) -> String {
        var parts = [count(record.copiedSkills.count, "shared skill"), count(record.mcpServers.count, "MCP server")]
        if let plugin = record.claudePlugin { parts.append("installed in Claude Code as \(plugin)") }
        return parts.joined(separator: ", ")
    }

    public static func kindLabel(_ row: SkillLibraryRow) -> String {
        let kind = switch row.kind {
        case .skill: "skill"
        case .command: "command"
        case .prompt: "prompt template"
        case .plugin: "Claude Code plugin"
        }
        guard let plugin = row.plugin else { return "\(kind), \(SkillLibrary.scopeLabel(row.scope))" }
        let state = plugin.isEnabled ? "enabled" : "disabled"
        return [kind, plugin.version.map { "v\($0)" }, state, plugin.source].compactMap(\.self).joined(separator: ", ")
    }

    public static func hookHeading(_ hook: PluginHook) -> String {
        var text = hook.event
        if let matcher = hook.matcher, !matcher.isEmpty { text += " matching \(matcher)" }
        text += hook.runsOnThisMac ? ", runs a command on this Mac" : ", a \(hook.type) hook"
        return text + " (\(hook.file))"
    }

    public static func accountLabel(_ home: AgentAccountHome) -> String {
        let name = home.label.isEmpty ? (home.isDefault ? "Default account" : home.id.rawValue) : home.label
        return "\(name), \(home.directory.path)"
    }

    public static func documentText(_ documentation: SlashCommandIndex.Documentation?, fallback: String) -> String {
        guard let documentation else { return fallback.isEmpty ? emptyLibrary : fallback }
        return documentation.lines.joined(separator: "\n") + (documentation.truncated ? "\n\u{2026}" : "")
    }

    public static func counts(_ plugin: PluginContents) -> String {
        [
            count(plugin.skills.count, "skill"), count(plugin.commands.count, "command"),
            count(plugin.agents.count, "agent"), count(plugin.hooks.count, "hook"),
            count(plugin.mcpServers.count, "MCP server"),
        ].joined(separator: ", ")
    }

    static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }

    static func firstLines(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let kept = lines.suffix(3).joined(separator: " ")
        return kept.count > 400 ? String(kept.prefix(399)) + "\u{2026}" : kept
    }
}
