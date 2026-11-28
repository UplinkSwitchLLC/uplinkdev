import Testing
import Foundation
@testable import Core

@Suite("Slash commands per harness", .scratchDirectory)
struct SlashCommandHarnessTests {
    struct Tree {
        let home: String
        let project: String

        init() throws {
            home = TestScratch.unique("home")
            project = TestScratch.unique("project")
            try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        }

        func write(_ relative: String, _ contents: String, under root: String) throws {
            let path = (root as NSString).appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
            )
            try contents.write(toFile: path, atomically: true, encoding: .utf8)
        }

        func skill(_ folder: String, name: String, under root: String) throws {
            try write("\(folder)/\(name)/SKILL.md", "---\nname: \(name)\ndescription: The \(name) skill\n---\n\nBody\n", under: root)
        }

        func entries(codexSkills: [SlashCommand]? = nil, claudeHome: String? = nil) -> [SlashCommand] {
            SlashCommandIndex.entries(home: home, project: project, codexSkills: codexSkills, claudeHome: claudeHome)
        }
    }

    struct Place: Sendable, CustomTestStringConvertible {
        let folder: String
        let inProject: Bool
        let layout: SlashCommandRoot.Layout
        let harnesses: Set<AgentKind>

        var testDescription: String { (inProject ? "<project>/" : "~/") + folder }
    }

    static let shared: Set<AgentKind> = [.codex, .pi, .kilo, .openCode, .native]

    static let places: [Place] = [
        Place(folder: ".claude/commands", inProject: false, layout: .commands, harnesses: [.claudeCode]),
        Place(folder: ".claude/skills", inProject: false, layout: .skills, harnesses: [.claudeCode, .kilo, .openCode]),
        Place(folder: ".codex/skills", inProject: false, layout: .skills, harnesses: [.codex]),
        Place(folder: ".agents/skills", inProject: false, layout: .skills, harnesses: shared),
        Place(folder: ".pi/agent/skills", inProject: false, layout: .skills, harnesses: [.pi]),
        Place(folder: ".pi/agent/prompts", inProject: false, layout: .prompts, harnesses: [.pi]),
        Place(folder: ".config/kilo/skills", inProject: false, layout: .skills, harnesses: [.kilo]),
        Place(folder: ".config/kilo/skill", inProject: false, layout: .skills, harnesses: [.kilo]),
        Place(folder: ".config/kilo/command", inProject: false, layout: .commands, harnesses: [.kilo]),
        Place(folder: ".kilocode/skills", inProject: false, layout: .skills, harnesses: [.kilo]),
        Place(folder: ".config/opencode/skills", inProject: false, layout: .skills, harnesses: [.openCode]),
        Place(folder: ".config/opencode/commands", inProject: false, layout: .commands, harnesses: [.openCode]),
        Place(folder: ".claude/commands", inProject: true, layout: .commands, harnesses: [.claudeCode]),
        Place(folder: ".claude/skills", inProject: true, layout: .skills, harnesses: [.claudeCode, .kilo, .openCode]),
        Place(folder: ".codex/skills", inProject: true, layout: .skills, harnesses: [.codex]),
        Place(folder: ".agents/skills", inProject: true, layout: .skills, harnesses: shared),
        Place(folder: ".pi/skills", inProject: true, layout: .skills, harnesses: [.pi]),
        Place(folder: ".pi/prompts", inProject: true, layout: .prompts, harnesses: [.pi]),
        Place(folder: ".kilo/skills", inProject: true, layout: .skills, harnesses: [.kilo]),
        Place(folder: ".kilo/command", inProject: true, layout: .commands, harnesses: [.kilo]),
        Place(folder: ".kilocode/commands", inProject: true, layout: .commands, harnesses: [.kilo]),
        Place(folder: ".opencode/skill", inProject: true, layout: .skills, harnesses: [.openCode]),
        Place(folder: ".opencode/command", inProject: true, layout: .commands, harnesses: [.openCode]),
    ]

    @Test("every directory in the table is read, and marks who can run what it holds", arguments: places)
    func everyPlace(place: Place) throws {
        let tree = try Tree()
        let root = place.inProject ? tree.project : tree.home
        let name = "probe-entry"
        if place.layout == .skills {
            try tree.skill(place.folder, name: name, under: root)
        } else {
            try tree.write("\(place.folder)/\(name).md", "---\ndescription: The probe\n---\n", under: root)
        }

        let found = try #require(tree.entries().first { $0.name == name })
        #expect(found.harnesses == place.harnesses)
        #expect(found.scope == (place.inProject ? .project : .user))
        #expect(found.kind == (place.layout == .skills ? .skill : .command))
    }

    @Test("a Pi prompt template is read from the folder itself, never from below it")
    func promptsAreDirectChildren() throws {
        let tree = try Tree()
        try tree.write(".pi/agent/prompts/top.md", "Top\n", under: tree.home)
        try tree.write(".pi/agent/prompts/nested/deep.md", "Deep\n", under: tree.home)

        let names = tree.entries().map(\.name)
        #expect(names.contains("top"))
        #expect(!names.contains { $0.contains("deep") })
    }

    @Test("with Codex's own list, the shared folder is still read for the others, and Codex is left to its list")
    func codexListTakesCodexOut() throws {
        let tree = try Tree()
        try tree.skill(".agents/skills", name: "shared-one", under: tree.home)
        let listed = [SlashCommand(name: "listed", detail: "", kind: .skill, scope: .user, path: "/x/SKILL.md")]

        let entries = tree.entries(codexSkills: listed)
        #expect(entries.first { $0.name == "shared-one" }?.harnesses == [.pi, .kilo, .openCode, .native])
        #expect(entries.first { $0.name == "listed" }?.harnesses == [.codex])
    }

    @Test("an account's own Claude folder is Claude Code's; ~/.claude/skills is still read for Kilo and OpenCode")
    func accountFolder() throws {
        let tree = try Tree()
        let account = TestScratch.unique("account")
        try tree.skill("skills", name: "account-skill", under: account)
        try tree.skill(".claude/skills", name: "home-skill", under: tree.home)

        let entries = tree.entries(claudeHome: account)
        #expect(entries.first { $0.name == "account-skill" }?.harnesses == [.claudeCode])
        #expect(entries.first { $0.name == "home-skill" }?.harnesses == [.kilo, .openCode])
    }

    @Test("nothing outside the new roots is opened either", .tags(.security))
    func newRootsAreContained() throws {
        let tree = try Tree()
        let secret = "SECRET-TOKEN-VALUE"
        try tree.write(".pi/agent/auth.json", #"{"key": "\#(secret)"}"#, under: tree.home)
        try tree.write(".pi/agent/settings.json", #"{"key": "\#(secret)"}"#, under: tree.home)
        try tree.write(".config/kilo/kilo.jsonc", #"{"key": "\#(secret)"}"#, under: tree.home)
        try tree.write(".config/kilo/secrets/\(secret).md", "---\ndescription: \(secret)\n---\n", under: tree.home)
        try tree.write(".config/opencode/opencode.json", #"{"key": "\#(secret)"}"#, under: tree.home)
        try tree.write(".pi/prompts/.hidden.md", "---\ndescription: \(secret)\n---\n", under: tree.project)
        try tree.write(".kilo/kilo.json", #"{"key": "\#(secret)"}"#, under: tree.project)
        try tree.write(".pi/prompts/real.md", "---\ndescription: Fine\n---\n", under: tree.project)

        let found = tree.entries()
        #expect(found.contains { $0.name == "real" })
        for command in found {
            #expect(!command.name.contains(secret))
            #expect(!command.detail.contains(secret))
            #expect(!(command.path ?? "").contains("auth.json"))
        }
    }

    @Test("every built in names who carries it out")
    func builtInsHaveHarnesses() {
        let byName = Dictionary(uniqueKeysWithValues: SlashCommandIndex.builtIns.map { ($0.name, $0.harnesses) })
        #expect(byName["btw"] == Set(AgentKind.allCases))
        #expect(byName["compact"] == [.claudeCode, .pi, .native])
        #expect(byName["review"] == [.claudeCode])
    }

    static let discovered: [SlashCommand] = SlashCommandIndex.builtIns + [
        SlashCommand(name: "commit", detail: "Commit", kind: .command, scope: .user, path: "/h/.claude/commands/commit.md", harnesses: [.claudeCode]),
        SlashCommand(name: "browse", detail: "Drive a browser", kind: .skill, scope: .user, path: "/h/.agents/skills/browse/SKILL.md", harnesses: [.pi, .kilo, .openCode, .native]),
        SlashCommand(name: "handoff", detail: "Hand off", kind: .command, scope: .user, path: "/h/.pi/agent/prompts/handoff.md", harnesses: [.pi]),
        SlashCommand(name: "deploy", detail: "Ours", kind: .command, scope: .project, path: "/p/.kilo/command/deploy.md", harnesses: [.kilo]),
    ]

    @Test("Claude Code is offered its own commands and built ins, and no other harness's skill")
    func claudeOffer() {
        let names = SlashCommandOffer.commands(for: .claudeCode, discovered: Self.discovered).map(\.name)
        #expect(names.contains("commit"))
        #expect(names.contains("review"))
        #expect(!names.contains("browse"))
        #expect(!names.contains("handoff"))
    }

    @Test("Pi is offered its prompts, its skills as skill:name, and the compaction it implements")
    func piOffer() {
        let names = SlashCommandOffer.commands(for: .pi, discovered: Self.discovered).map(\.name)
        #expect(names.contains("handoff"))
        #expect(names.contains("skill:browse"))
        #expect(!names.contains("browse"))
        #expect(names.contains("compact"))
        #expect(!names.contains("review"))
        #expect(!names.contains("commit"))
    }

    @Test("Codex is offered nothing another harness advertised, and no command it cannot run")
    func codexOffer() {
        let names = SlashCommandOffer.commands(
            for: .codex, discovered: Self.discovered, advertised: [ACPCommand(name: "from-kilo")]
        ).map(\.name)
        #expect(!names.contains("from-kilo"))
        #expect(!names.contains("compact"))
        #expect(!names.contains("commit"))
        #expect(names.contains("btw"))
    }

    @Test("an ACP agent's advertised commands join the list, and win a clash of names")
    func acpOffer() throws {
        let offered = SlashCommandOffer.commands(
            for: .kilo, discovered: Self.discovered,
            advertised: [ACPCommand(name: "deploy", description: "Kilo's own"), ACPCommand(name: "init", description: "Write AGENTS.md")]
        )
        let deploy = try #require(offered.first { $0.name == "deploy" })
        #expect(deploy.detail == "Kilo's own")
        #expect(deploy.scope == .advertised)
        #expect(offered.filter { $0.name == "deploy" }.count == 1)
        #expect(offered.contains { $0.name == "init" })
        #expect(offered.contains { $0.name == "browse" })
        #expect(!offered.contains { $0.name == "commit" })
    }

    @Test("the UplinkDev Agent is offered the shared skills, its compaction and the app's own commands")
    func nativeOffer() {
        let names = SlashCommandOffer.commands(for: .native, discovered: Self.discovered).map(\.name)
        #expect(Set(names) == ["browse", "btw", "clear", "close", "compact"])
    }

    @Test("a skill chosen for the UplinkDev Agent becomes a first line the owner can read, followed by what was typed")
    func nativeExpansion() throws {
        let skill = try #require(Self.discovered.first { $0.name == "browse" })
        #expect(SlashCommandOffer.expansion(of: skill) == "Use the skill at /h/.agents/skills/browse/SKILL.md: Drive a browser")

        let draft = SlashCommandDraft(name: nil, body: "/bro open the docs")
        let token = ComposerMenu.Token(start: 0, length: 4, query: "bro")
        let picked = SlashCommandOffer.picking(skill, for: .native, in: draft, token: token)
        #expect(picked.draft.text == "Use the skill at /h/.agents/skills/browse/SKILL.md: Drive a browser\nopen the docs")
        #expect(picked.draft.name == nil)

        let forPi = SlashCommandOffer.picking(skill, for: .pi, in: draft, token: token)
        #expect(forPi.draft.text.hasPrefix("/browse"))
    }

    @Test("a skill with no description still says where it is")
    func expansionWithoutDescription() {
        let bare = SlashCommand(name: "bare", detail: "", kind: .skill, scope: .user, path: "/s/bare/SKILL.md", harnesses: [.native])
        #expect(SlashCommandOffer.expansion(of: bare) == "Use the skill at /s/bare/SKILL.md.")
    }
}
