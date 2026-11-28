import Foundation

public enum SlashCommandOffer {
    public static let acpHarnesses: Set<AgentKind> = [.grok, .antigravity, .kilo, .openCode, .custom]
    public static let piSkillPrefix = "skill:"

    public static func latest(_ entries: [SlashCommand]) -> [SlashCommand] {
        var byName: [String: SlashCommand] = [:]
        for entry in entries { byName[entry.name] = entry }
        return byName.values.sorted { $0.name < $1.name }
    }

    public static func commands(
        for kind: AgentKind, discovered: [SlashCommand], advertised: [ACPCommand] = []
    ) -> [SlashCommand] {
        var offered = discovered.filter { $0.harnesses.contains(kind) }.map { named($0, for: kind) }
        if acpHarnesses.contains(kind) {
            offered += advertised.compactMap { command in
                SlashCommandIndex.sanitised(command.name).map {
                    SlashCommand(
                        name: $0, detail: SlashCommandIndex.clean(command.description),
                        kind: .command, scope: .advertised, harnesses: [kind]
                    )
                }
            }
        }
        return latest(offered)
    }

    static func named(_ command: SlashCommand, for kind: AgentKind) -> SlashCommand {
        guard kind == .pi, command.kind == .skill, !command.name.hasPrefix(piSkillPrefix) else { return command }
        var renamed = command
        renamed.name = piSkillPrefix + command.name
        return renamed
    }

    public static func expands(_ command: SlashCommand, for kind: AgentKind) -> Bool {
        kind == .native && command.kind == .skill && command.path != nil
    }

    public static func expansion(of command: SlashCommand) -> String? {
        guard let path = command.path else { return nil }
        let detail = command.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "Use the skill at \(path)." : "Use the skill at \(path): \(detail)"
    }

    public static func picking(
        _ command: SlashCommand, for kind: AgentKind, in draft: SlashCommandDraft, token: ComposerMenu.Token
    ) -> SlashCommandDraft.Insertion {
        guard expands(command, for: kind), let line = expansion(of: command) else {
            return draft.picking(command: command.name, token: token)
        }
        let body = draft.body as NSString
        let start = min(max(token.start, 0), body.length)
        let end = min(max(token.end, start), body.length)
        let before = body.substring(to: start)
        var after = body.substring(from: end)
        if after.hasPrefix(" ") { after.removeFirst() }
        let typed = (before + after).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = typed.isEmpty ? line + "\n" : line + "\n" + typed
        return SlashCommandDraft.Insertion(
            draft: SlashCommandDraft(name: draft.name, body: text),
            caret: (text as NSString).length
        )
    }
}
