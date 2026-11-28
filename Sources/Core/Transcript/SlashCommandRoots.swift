import Foundation

public struct SlashCommandRoot: Sendable, Hashable {
    public enum Layout: Sendable, Hashable {
        case commands
        case skills
        case prompts
    }

    public var directory: String
    public var layout: Layout
    public var scope: SlashCommand.Scope
    public var harnesses: Set<AgentKind>

    public init(directory: String, layout: Layout, scope: SlashCommand.Scope, harnesses: Set<AgentKind>) {
        self.directory = directory
        self.layout = layout
        self.scope = scope
        self.harnesses = harnesses
    }
}

public enum SlashCommandRoots {
    public static let sharedSkillReaders: Set<AgentKind> = [.pi, .kilo, .openCode, .native]
    public static let claudeSkillReaders: Set<AgentKind> = [.claudeCode, .kilo, .openCode]
    static let kiloFolders = [".config/kilo", ".kilo", ".kilocode"]
    static let kiloProjectFolders = [".kilo", ".kilocode"]

    public static func user(home: String, claudeRoot: String, codexRoot: String, codexOnDisk: Bool) -> [SlashCommandRoot] {
        let shared = codexOnDisk ? sharedSkillReaders.union([.codex]) : sharedSkillReaders
        let ownClaude = "\(home)/.claude"
        var roots = [
            SlashCommandRoot(directory: "\(claudeRoot)/commands", layout: .commands, scope: .user, harnesses: [.claudeCode]),
            SlashCommandRoot(
                directory: "\(claudeRoot)/skills", layout: .skills, scope: .user,
                harnesses: claudeRoot == ownClaude ? claudeSkillReaders : [.claudeCode]
            ),
        ]
        if claudeRoot != ownClaude {
            roots.append(SlashCommandRoot(
                directory: "\(ownClaude)/skills", layout: .skills, scope: .user,
                harnesses: claudeSkillReaders.subtracting([.claudeCode])
            ))
        }
        if codexOnDisk {
            roots.append(SlashCommandRoot(directory: "\(codexRoot)/skills/.system", layout: .skills, scope: .user, harnesses: [.codex]))
            roots.append(SlashCommandRoot(directory: "\(codexRoot)/skills", layout: .skills, scope: .user, harnesses: [.codex]))
        }
        roots.append(SlashCommandRoot(directory: "\(home)/.agents/skills", layout: .skills, scope: .user, harnesses: shared))
        roots += pi(base: "\(home)/.pi/agent", scope: .user)
        roots += kiloFolders.flatMap { kilo(base: "\(home)/\($0)", scope: .user, harness: .kilo) }
        roots += kilo(base: "\(home)/.config/opencode", scope: .user, harness: .openCode)
        return roots
    }

    public static func project(_ project: String, codexOnDisk: Bool) -> [SlashCommandRoot] {
        let shared = codexOnDisk ? sharedSkillReaders.union([.codex]) : sharedSkillReaders
        var roots = [
            SlashCommandRoot(directory: "\(project)/.claude/commands", layout: .commands, scope: .project, harnesses: [.claudeCode]),
            SlashCommandRoot(directory: "\(project)/.claude/skills", layout: .skills, scope: .project, harnesses: claudeSkillReaders),
        ]
        if codexOnDisk {
            roots.append(SlashCommandRoot(directory: "\(project)/.codex/skills", layout: .skills, scope: .project, harnesses: [.codex]))
        }
        roots.append(SlashCommandRoot(directory: "\(project)/.agents/skills", layout: .skills, scope: .project, harnesses: shared))
        roots += pi(base: "\(project)/.pi", scope: .project)
        roots += kiloProjectFolders.flatMap { kilo(base: "\(project)/\($0)", scope: .project, harness: .kilo) }
        roots += kilo(base: "\(project)/.opencode", scope: .project, harness: .openCode)
        return roots
    }

    static func pi(base: String, scope: SlashCommand.Scope) -> [SlashCommandRoot] {
        [
            SlashCommandRoot(directory: "\(base)/skills", layout: .skills, scope: scope, harnesses: [.pi]),
            SlashCommandRoot(directory: "\(base)/prompts", layout: .prompts, scope: scope, harnesses: [.pi]),
        ]
    }

    static func kilo(base: String, scope: SlashCommand.Scope, harness: AgentKind) -> [SlashCommandRoot] {
        ["skill", "skills"].map {
            SlashCommandRoot(directory: "\(base)/\($0)", layout: .skills, scope: scope, harnesses: [harness])
        } + ["command", "commands"].map {
            SlashCommandRoot(directory: "\(base)/\($0)", layout: .commands, scope: scope, harnesses: [harness])
        }
    }

    public static let appHandled: Set<AgentKind> = Set(AgentKind.allCases)
    public static let compacting: Set<AgentKind> = [.claudeCode, .pi, .native]

    public static func harnesses(ofBuiltIn name: String) -> Set<AgentKind> {
        switch name {
        case "btw", "clear", "close": appHandled
        case "compact": compacting
        default: [.claudeCode]
        }
    }
}
