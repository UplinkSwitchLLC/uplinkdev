import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum SkillsProbe {
    private static let flag = "--skills-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-skills")
    }

    private struct Scene {
        var name: String
        var size: CGSize
        var view: AnyView
    }

    private static let home = "/Users/owner"

    private static let rows: [SkillLibraryRow] = [
        SkillLibraryRow(
            name: "superpowers", detail: "Core skills library: TDD, debugging, collaboration patterns", kind: .plugin,
            scope: .plugin("superpowers"), harnesses: [.claudeCode], path: "\(home)/.claude/plugins/cache/superpowers/6.3.0",
            plugin: InstalledPlugin(key: "superpowers@official", version: "6.3.0", source: "https://github.com/obra/superpowers.git", isEnabled: true)
        ),
        SkillLibraryRow(
            name: "review-diff", detail: "Review the current branch's diff with a second model", kind: .command,
            scope: .user, harnesses: [.claudeCode], path: "\(home)/.claude/commands/review-diff.md"
        ),
        SkillLibraryRow(
            name: "browser-use", detail: "Direct browser control for web interaction and screenshots", kind: .skill,
            scope: .user, harnesses: [.codex, .pi, .kilo, .openCode, .native], path: "\(home)/.agents/skills/browser-use/SKILL.md"
        ),
        SkillLibraryRow(
            name: "handoff", detail: "Summarise this session into HANDOFF.md", kind: .prompt,
            scope: .user, harnesses: [.pi], path: "\(home)/.pi/agent/prompts/handoff.md"
        ),
        SkillLibraryRow(
            name: "cloudflare", detail: "Deploy and debug Workers, D1 and R2", kind: .skill,
            scope: .user, harnesses: [.kilo], path: "\(home)/.config/kilo/skills/cloudflare/SKILL.md"
        ),
    ]

    private static let manifest = SkillImportManifest(records: [
        SkillImportRecord(
            key: "release-kit@github.com/example/release-kit", name: "release-kit", source: "github.com/example/release-kit",
            claudePlugin: "release-kit@example-tools",
            copiedSkills: ["\(home)/.agents/skills/release-kit-changelog", "\(home)/.agents/skills/release-kit-tagging"],
            mcpServers: [MCPServerID("release-tracker")]
        ),
    ])

    private static let plugin = PluginContents(
        name: "release-kit", version: "1.4.0", detail: "Cut, tag and announce a release from the terminal.",
        root: "/tmp/release-kit",
        skills: [
            PluginPart(name: "changelog", detail: "Write the changelog from merged pull requests", path: "/tmp/release-kit/skills/changelog/SKILL.md"),
            PluginPart(name: "tagging", detail: "Choose the next version and tag it", path: "/tmp/release-kit/skills/tagging/SKILL.md"),
        ],
        commands: [PluginPart(name: "ship", detail: "Run the whole release", path: "/tmp/release-kit/commands/ship.md")],
        hooks: [
            PluginHook(
                event: "PostToolUse", matcher: "Bash", type: "command",
                command: "node \"${CLAUDE_PLUGIN_ROOT}/hooks/record-release.js\" --quiet", file: "hooks/hooks.json"
            ),
        ],
        mcpServers: [
            MCPServerCandidate(
                origin: MCPImportOrigin(label: ".mcp.json", path: "/tmp/release-kit/.mcp.json"), name: "release-tracker",
                transport: .stdio(command: "npx", arguments: ["-y", "@example/release-tracker"], environment: ["TRACKER_TOKEN": "keychain:x"])
            ),
        ]
    )

    private static let fetched = PluginFetched(
        source: PluginSource(owner: "example", repository: "release-kit"),
        scratch: "/tmp/release-kit", root: "/tmp/release-kit",
        archive: .marketplace(name: "example-tools", listings: [MarketplaceListing(name: "release-kit", detail: "", contents: plugin)])
    )

    private static let discovered: [SlashCommand] = SlashCommandIndex.builtIns + [
        SlashCommand(name: "review-diff", detail: "Review the current branch's diff", kind: .command, scope: .user, harnesses: [.claudeCode]),
        SlashCommand(name: "superpowers:brainstorming", detail: "Explore an idea before building it", kind: .skill, scope: .plugin("superpowers"), harnesses: [.claudeCode]),
        SlashCommand(name: "browser-use", detail: "Direct browser control", kind: .skill, scope: .user, harnesses: [.pi, .kilo, .openCode, .native]),
        SlashCommand(name: "handoff", detail: "Summarise this session into HANDOFF.md", kind: .command, scope: .user, harnesses: [.pi]),
    ]

    private static func menu(for kind: AgentKind) -> some View {
        SlashCommandMenu(
            matches: SlashCommand.rank(SlashCommandOffer.commands(for: kind, discovered: discovered), query: ""),
            query: "", isLoaded: true, selectedIndex: 0, maxHeight: 420, availableWidth: 460, onPick: { _ in }
        )
        .padding(20)
    }

    private static func scenes() -> [Scene] {
        [
            Scene(name: "settings", size: CGSize(width: 720, height: 640), view: AnyView(
                SkillsSettingsView(loads: false).environment(AppModel())
            )),
            Scene(name: "detail", size: CGSize(width: 620, height: 560), view: AnyView(
                SkillDetailSheet(
                    row: rows[2],
                    documentation: SlashCommandIndex.Documentation(
                        lines: ["# Browser use", "", "Drive a real browser over CDP.", "", "1. Open the page.", "2. Read it before you click."],
                        truncated: false
                    ),
                    onDone: {}
                )
            )),
            Scene(name: "import-preview", size: CGSize(width: 640, height: 1700), view: AnyView(
                PluginImportSheet(model: .shared, link: "https://github.com/example/release-kit", ticked: true, onDone: {})
            )),
            Scene(name: "slash-claude", size: CGSize(width: 500, height: 480), view: AnyView(menu(for: .claudeCode))),
            Scene(name: "slash-pi", size: CGSize(width: 500, height: 300), view: AnyView(menu(for: .pi))),
        ]
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        var written = 0
        var wanted = 0
        for scene in scenes() {
            SkillLibraryModel.shared.seed(
                rows: rows, manifest: manifest, phase: scene.name == "import-preview" ? .preview(fetched) : .idle
            )
            for scheme in [ColorScheme.light, .dark] {
                wanted += 1
                guard let drawn = await OffscreenSnapshot.png(
                    of: scene.view, size: scene.size, scheme: scheme, background: Palette.surface
                ) else { continue }
                do {
                    try drawn.write(to: URL(filePath: directory + "/\(scene.name)-\(scheme).png"))
                    written += 1
                } catch {
                    FileHandle.standardError.write(Data("\(scene.name): \(error)\n".utf8))
                }
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(wanted)\n".utf8))
        exit(written == wanted ? 0 : 1)
    }
}
#endif
