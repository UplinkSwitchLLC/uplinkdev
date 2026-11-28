import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum LauncherProbe {
    private static let flag = "--launcher-probe"

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-launcher")
    }

    private struct Scene {
        var name: String
        var size: CGSize
        var view: AnyView
    }

    private static let github = MCPServerDefinition(
        id: MCPServerID("github"), name: "github", transport: .stdio(command: "npx", arguments: ["github-mcp"], environment: [:])
    )
    private static let docs = MCPServerDefinition(
        id: MCPServerID("docs"), name: "docs", transport: .http(url: "https://docs.example.com/mcp", headers: [:])
    )
    private static let linear = MCPServerDefinition(
        id: MCPServerID("linear"), name: "linear", transport: .http(url: "https://mcp.linear.app/mcp", headers: [:]),
        isEnabled: false
    )
    private static let hub = MCPHub(servers: [github, docs, linear])

    private static let review = ModelPreset(
        id: ModelPresetID("review"), name: "Review", model: "gateway:abliterated", effort: "high", backend: .kilo,
        permissionMode: .auto, mcpServers: [github.id, docs.id], skills: ["review-diff"], count: 3
    )
    private static let opus = ModelPreset(
        id: ModelPresetID("opus"), name: "Opus 5 High", model: "opus", effort: "high", backend: .claudeCode,
        permissionMode: .acceptEdits, account: .pool
    )
    private static let codex = ModelPreset(
        id: ModelPresetID("codex"), name: "Codex Sol", model: "gpt-5.6-sol", effort: "medium", backend: .codex,
        permissionMode: .autoReview, baseBranch: "release"
    )
    private static let pi = ModelPreset(
        id: ModelPresetID("pi"), name: "Pi scout", model: "gateway:scout", effort: "", backend: .pi,
        permissionMode: .auto, skills: ["browser-use"]
    )
    private static let list = ModelPresetList(presets: [opus, review, codex, pi], defaultID: opus.id)
    private static let repo = Repo(id: RepoID("uplinkswitch"), name: "uplinkswitch", path: "/tmp/uplinkswitch")

    private static let facts = LaunchFacts(
        installed: [.claudeCode, .codex, .kilo, .native],
        gateway: LaunchGatewayFacts(isRunning: true, names: ["abliterated", "scout"]),
        branches: ["main"],
        hub: hub,
        accounts: LaunchAccountFacts(members: [AgentAccountID("work"), AgentAccountID("home")], poolPicks: true)
    )

    private static func palette(_ typed: String, facts: LaunchFacts = facts) -> some View {
        let presets = LaunchRecency(recent: [review.id]).ordered(list)
        let line = QuickLaunchLine.parse(typed, presets: presets, repos: [repo])
        let hits = SearchPanelLaunch.hits(line, defaultID: list.defaultID)
        let plan = hits.first.map {
            LaunchPlan.make(preset: $0.preset, repo: repo, prompt: $0.prompt, count: $0.count, facts: facts)
        }
        let footer = QuickLaunchFooter.make(plan: plan, accounts: facts.accounts, projectProblem: line.projectProblem)
        return MenuPanel {
            HStack(spacing: Metrics.spacing) {
                Image(systemName: "magnifyingglass")
                    .font(Typo.labelEmphasis)
                    .searchPanelInk(SearchPanelRowInk.detail())
                Chip(text: SearchPanelMode.launch.pill ?? "")
                Text(typed.isEmpty ? QuickLaunchFooter.placeholder : typed)
                    .foregroundStyle(typed.isEmpty ? Palette.textTertiary : Palette.textPrimary)
                    .lineLimit(1)
                Spacer()
            }
            .frame(height: Metrics.controlHeight)
            .padding(.horizontal, Metrics.inset)
            .padding(.vertical, Metrics.spacingWide)
            Hairline()
            VStack(alignment: .leading, spacing: SearchPanelRowMetrics.gap) {
                SearchPanelSectionHeading(title: "Launch Presets")
                ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                    SearchPanelPresetRow(hit: hit, isSelected: index == 0, onPick: {}, onHover: {})
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Metrics.spacingSmall)
            .frame(height: 230, alignment: .top)
            QuickLaunchFooterView(footer: footer)
            SearchPanelFooter(keys: SearchPanelKeys.footer(for: .launch, isSearching: !typed.isEmpty), summary: nil)
        }
        .frame(width: SearchPanelLayout.minimumWidth + 80)
        .padding(24)
    }

    private static func scenes() -> [Scene] {
        var off = facts
        off.gateway = LaunchGatewayFacts(isRunning: false)
        off.installed = [.claudeCode, .codex, .native]
        return [
            Scene(name: "launch-empty", size: CGSize(width: 760, height: 520), view: AnyView(palette(""))),
            Scene(name: "launch-matched", size: CGSize(width: 760, height: 520), view: AnyView(palette("rev fix the flaky login test \u{00D7}3"))),
            Scene(name: "launch-problem", size: CGSize(width: 760, height: 560), view: AnyView(palette("rev tidy the docs", facts: off))),
            Scene(name: "launch-codex-fallback", size: CGSize(width: 760, height: 520), view: AnyView(palette("codex @upl bump the version x2"))),
            Scene(name: "editor", size: CGSize(width: 560, height: 700), view: AnyView(
                ModelPresetEditor(draft: ModelPresetDraft(preset: review), loads: false, onSave: { _ in }, onCancel: {})
                    .environment(AppModel())
            )),
            Scene(name: "editor-claude", size: CGSize(width: 560, height: 700), view: AnyView(
                ModelPresetEditor(draft: ModelPresetDraft(preset: opus), loads: false, onSave: { _ in }, onCancel: {})
                    .environment(AppModel())
            )),
        ]
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        MCPHubModel.shared.seed(hub)
        SkillLibraryModel.shared.seed(rows: [
            SkillLibraryRow(
                name: "review-diff", detail: "Review the current branch's diff with a second model", kind: .command,
                scope: .user, harnesses: [.claudeCode, .kilo], path: "/Users/owner/.claude/commands/review-diff.md"
            ),
            SkillLibraryRow(
                name: "browser-use", detail: "Direct browser control for web interaction", kind: .skill,
                scope: .user, harnesses: [.codex, .pi, .kilo, .native], path: "/Users/owner/.agents/skills/browser-use/SKILL.md"
            ),
            SkillLibraryRow(
                name: "cloudflare", detail: "Deploy and debug Workers, D1 and R2", kind: .skill,
                scope: .user, harnesses: [.kilo], path: "/Users/owner/.config/kilo/skills/cloudflare/SKILL.md"
            ),
        ])
        var written = 0
        var wanted = 0
        for scene in scenes() {
            for scheme in [ColorScheme.light, .dark] {
                wanted += 1
                guard let drawn = await OffscreenSnapshot.png(
                    of: scene.view, size: scene.size, scheme: scheme, background: Palette.windowBackground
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
