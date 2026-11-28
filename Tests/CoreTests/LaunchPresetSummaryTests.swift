import Foundation
import Testing
@testable import Core

@Suite("Launch preset wording")
struct LaunchPresetSummaryTests {
    static let review = LaunchPlanTests.preset(servers: [LaunchPlanTests.github.id, LaunchPlanTests.docs.id], count: 3)

    @Test("The footer says exactly what Return will do")
    func footer() {
        let plan = LaunchPlanTests.plan(Self.review)
        #expect(LaunchPresetSummary.footer(plan) == "3 worktrees in uplinkswitch from main, Kilo, gateway:abliterated, high, 2 MCP servers")

        let one = LaunchPlanTests.plan(
            LaunchPlanTests.preset(.claudeCode, model: "", account: .named(AgentAccountID("work")), skills: ["a"], base: "release")
        )
        let footer = QuickLaunchFooter.make(plan: one, accounts: LaunchPlanTests.facts.accounts)
        #expect(footer.sentence == "1 worktree in uplinkswitch from release, Claude Code, agent default model, high, 2 MCP servers, 1 skill, Work")
        #expect(footer.canLaunch)
    }

    @Test("The footer carries the plan's notes and problems, or the project's")
    func footerProblems() {
        var off = LaunchPlanTests.facts
        off.gateway = LaunchGatewayFacts(isRunning: false)
        let blocked = QuickLaunchFooter.make(plan: LaunchPlanTests.plan(Self.review, facts: off), accounts: off.accounts)
        #expect(blocked.problems == [LaunchWording.gatewayOff("gateway:abliterated")])
        #expect(!blocked.canLaunch)

        let lost = QuickLaunchFooter.make(plan: nil, accounts: LaunchAccountFacts(), projectProblem: "No project is called x.")
        #expect(lost.problems == ["No project is called x."])
        #expect(QuickLaunchFooter.make(plan: nil, accounts: LaunchAccountFacts()).problems == [QuickLaunchFooter.noProject])
    }

    @Test("The settings row says every launch field compactly")
    func row() {
        var preset = Self.review
        preset.skills = ["a", "b"]
        preset.baseBranch = "release"
        #expect(
            LaunchPresetSummary.row(preset, modelLabel: "gateway:abliterated", effortLabel: "High")
                == "Kilo \u{00B7} gateway:abliterated \u{00B7} High \u{00B7} \(PermissionMode.auto.label(on: .kilo)) \u{00B7} \u{00D7}3 \u{00B7} from release \u{00B7} 2 MCP servers \u{00B7} 2 skills"
        )
        let claude = LaunchPlanTests.preset(.claudeCode, model: "opus", account: .pool, servers: [])
        #expect(
            LaunchPresetSummary.row(claude, modelLabel: "Opus", effortLabel: "High")
                == "Claude Code \u{00B7} Opus \u{00B7} High \u{00B7} \(PermissionMode.auto.label(on: .claudeCode)) \u{00B7} no MCP servers \u{00B7} account pool"
        )
        let named = LaunchPlanTests.preset(.claudeCode, model: "opus", account: .named(AgentAccountID("w")))
        #expect(LaunchPresetSummary.row(named, modelLabel: "Opus", effortLabel: "High", accountName: "Work").hasSuffix("Work"))
    }

    @Test("Recency: the default first, then the most recently launched, then the rest in list order")
    func recency() {
        let names = ["A", "B", "C", "D"].map(QuickLaunchLineTests.preset)
        var list = ModelPresetList(presets: names)
        list.setDefault(names[2].id)
        let recency = LaunchRecency().noting(names[1].id).noting(names[3].id).noting(names[2].id)
        #expect(recency.recent.map(\.rawValue) == ["C", "D", "B"])
        #expect(recency.ordered(list).map(\.name) == ["C", "D", "B", "A"])
        #expect(LaunchRecency.decode(recency.encoded()) == recency)
        #expect(LaunchRecency(recent: (0..<30).map { ModelPresetID("\($0)") }).recent.count == LaunchRecency.limit)
    }

    @Test("Quick Search lists matching presets at the top, as launchable rows")
    func inline() {
        let list = ModelPresetList(presets: QuickLaunchLineTests.presets)
        let listing = SearchPanelResults.build(
            query: "rev fix it", repos: QuickLaunchLineTests.repos, workspaces: [], archived: [], transcripts: [],
            scope: .all, presets: list.presets
        )
        guard case .preset(let hit) = listing.rows.first else {
            Issue.record("no preset row first")
            return
        }
        #expect(hit.preset.name == "Review")
        #expect(hit.prompt == "fix it")
        #expect(listing.sections.first?.id == "launch")
        let unrelated = SearchPanelResults.build(
            query: "zzz", repos: [], workspaces: [], archived: [], transcripts: [], scope: .all, presets: list.presets
        )
        #expect(!unrelated.rows.contains { if case .preset = $0 { true } else { false } })
    }

    @Test("The editor's skill choices are the harness's own, chosen ones first, searchable")
    func skillChoices() {
        let rows = [
            SkillLibraryRow(name: "zeta", detail: "", kind: .skill, scope: .user, harnesses: [.codex], path: "/z"),
            SkillLibraryRow(name: "alpha", detail: "", kind: .skill, scope: .user, harnesses: [.codex], path: "/a"),
            SkillLibraryRow(name: "claude-only", detail: "", kind: .command, scope: .user, harnesses: [.claudeCode], path: "/c"),
            SkillLibraryRow(name: "plugin", detail: "", kind: .plugin, scope: .user, harnesses: [.codex], path: "/p"),
        ]
        let words = LaunchPresetEditorWording.self
        #expect(words.skillChoices(rows, for: .codex, matching: "", keeping: ["zeta"]).map(\.name) == ["zeta", "alpha"])
        #expect(words.skillChoices(rows, for: .codex, matching: "alp", keeping: []).map(\.name) == ["alpha"])
        #expect(words.toggling("a", in: ["a", "b"]) == ["b"])
        #expect(words.toggling("c", in: ["a"]) == ["a", "c"])
    }

    @Test("The front project: the selected workspace's, else the last active, else the first")
    func frontProject() {
        let repos = QuickLaunchLineTests.repos
        let old = Workspace(
            id: WorkspaceID("o"), repoID: repos[0].id, name: "o", branch: "o", path: "/o",
            baseBranch: "main", lastActivityAt: Date(timeIntervalSince1970: 10)
        )
        let new = Workspace(
            id: WorkspaceID("n"), repoID: repos[1].id, name: "n", branch: "n", path: "/n",
            baseBranch: "main", lastActivityAt: Date(timeIntervalSince1970: 20)
        )
        #expect(QuickLaunchProject.front(selected: old, workspaces: [old, new], repos: repos)?.id == repos[0].id)
        #expect(QuickLaunchProject.front(selected: nil, workspaces: [old, new], repos: repos)?.id == repos[1].id)
        #expect(QuickLaunchProject.front(selected: nil, workspaces: [], repos: repos)?.id == repos[0].id)
        #expect(QuickLaunchProject.front(selected: nil, workspaces: [], repos: []) == nil)
    }
}
