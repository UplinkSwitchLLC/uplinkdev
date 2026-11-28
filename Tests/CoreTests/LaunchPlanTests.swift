import Foundation
import Testing
@testable import Core

@Suite("Launch plans")
struct LaunchPlanTests {
    static let repo = Repo(id: RepoID("r"), name: "uplinkswitch", path: "/tmp/uplinkswitch")
    static let github = MCPServerDefinition(
        id: MCPServerID("github"), name: "github", transport: .stdio(command: "gh-mcp", arguments: [], environment: [:])
    )
    static let docs = MCPServerDefinition(
        id: MCPServerID("docs"), name: "docs", transport: .http(url: "https://docs.example/mcp", headers: [:])
    )
    static let linear = MCPServerDefinition(
        id: MCPServerID("linear"), name: "linear", transport: .http(url: "https://linear.example/mcp", headers: [:]),
        isEnabled: false
    )
    static let hub = MCPHub(servers: [github, docs, linear])

    static func preset(
        _ backend: AgentKind = .kilo, model: String = "gateway:abliterated", account: LaunchAccount? = nil,
        servers: [MCPServerID]? = nil, skills: [String]? = nil, base: String? = nil, count: Int? = nil
    ) -> ModelPreset {
        ModelPreset(
            name: "Review", model: model, effort: "high", backend: backend, permissionMode: .auto,
            account: account, mcpServers: servers, skills: skills, baseBranch: base, count: count
        )
    }

    static let facts = LaunchFacts(
        installed: [.claudeCode, .codex, .kilo, .pi, .native],
        models: [.codex: [AgentModel(id: "gpt-5.5", displayName: "GPT-5.5")]],
        gateway: LaunchGatewayFacts(isRunning: true, names: ["abliterated"]),
        branches: ["main", "release"],
        hub: hub,
        discovered: [
            SlashCommand(
                name: "browser-use", detail: "Drive a browser", kind: .skill, scope: .user,
                path: "/skills/browser-use/SKILL.md", harnesses: [.native, .pi]
            ),
        ],
        accounts: LaunchAccountFacts(
            members: [AgentAccountID("work"), AgentAccountID("home")],
            names: [AgentAccountID("work"): "Work", AgentAccountID("home"): "Home", AgentAccountID("solo"): "Solo"],
            poolPicks: true
        )
    )

    static func plan(
        _ preset: ModelPreset, prompt: String = "fix the login", count: Int? = nil, name: String? = nil,
        facts: LaunchFacts = facts
    ) -> LaunchPlan {
        LaunchPlan.make(preset: preset, repo: repo, prompt: prompt, count: count, name: name, facts: facts)
    }

    @Test("The preset's controls go on every order")
    func controls() throws {
        let made = Self.plan(Self.preset(count: 2))
        #expect(made.canStart)
        #expect(made.orders.count == 2)
        for order in made.orders {
            #expect(order.controls.agentKind == .kilo)
            #expect(order.controls.model == "gateway:abliterated")
            #expect(order.controls.effort == "high")
            #expect(order.controls.permissionMode == .auto)
            #expect(order.prompt == "fix the login")
        }
        #expect(Set(made.orders.map(\.id)).count == 2)
    }

    @Test("The count: the preset's, an override, held to eight, and to the allowance's room", arguments: [
        (nil as Int?, 3 as Int?, LaunchFacts.allowanceFree, 3, false),
        (5, 3, LaunchFacts.allowanceFree, 5, false),
        (12, nil, LaunchFacts.allowanceFree, 8, true),
        (0, nil, LaunchFacts.allowanceFree, 1, false),
        (4, nil, LaunchFacts.roomForTwo, 2, true),
    ])
    func counts(override: Int?, stored: Int?, facts: LaunchFacts, expected: Int, noted: Bool) {
        let made = Self.plan(Self.preset(count: stored), count: override, facts: facts)
        #expect(made.orders.count == expected)
        #expect(!made.notes.isEmpty == noted)
        #expect(made.problems.isEmpty)
    }

    @Test("No room left under the allowance stops the launch with its own sentence")
    func noRoom() {
        var full = Self.facts
        full.allowance = .running(limit: 8)
        full.started = 8
        let made = Self.plan(Self.preset(), facts: full)
        #expect(!made.canStart)
        #expect(made.orders.isEmpty)
        #expect(made.problems == [WorkspaceStartAllowance.running(limit: 8).refusal(count: 8)])
    }

    @Test("Names: the namer's when none was typed, numbered when one was and there are several")
    func names() {
        #expect(Self.plan(Self.preset(count: 3)).orders.map(\.name) == [nil, nil, nil])
        #expect(Self.plan(Self.preset(count: 3), name: "login").orders.map(\.name) == ["login-1", "login-2", "login-3"])
        #expect(Self.plan(Self.preset(), name: " login ").orders.map(\.name) == ["login"])
    }

    @Test("The base branch: the project's default, the preset's, or the default with a note")
    func baseBranch() {
        let plain = Self.plan(Self.preset())
        #expect(plain.base == "main")
        #expect(plain.orders.first?.baseBranch == nil)

        let release = Self.plan(Self.preset(base: "release"))
        #expect(release.base == "release")
        #expect(release.orders.first?.baseBranch == "release")
        #expect(release.notes.isEmpty)

        let missing = Self.plan(Self.preset(base: "hotfix"))
        #expect(missing.base == "main")
        #expect(missing.orders.first?.baseBranch == nil)
        #expect(missing.notes == ["uplinkswitch has no branch called hotfix, so this starts from main."])
        #expect(missing.canStart)

        var unknown = Self.facts
        unknown.branches = nil
        #expect(Self.plan(Self.preset(base: "hotfix"), facts: unknown).orders.first?.baseBranch == "hotfix")
    }

    @Test("MCP servers: the default writes nothing, a choice switches exactly those on")
    func mcpServers() throws {
        let plain = Self.plan(Self.preset())
        #expect(plain.orders.first?.mcpSelection == nil)
        #expect(plain.mcpServerCount == 2)

        let chosen = Self.plan(Self.preset(servers: [Self.docs.id, Self.linear.id, MCPServerID("gone")]))
        let selection = try #require(chosen.orders.first?.mcpSelection)
        #expect(Self.hub.servers(applying: selection).map(\.name) == ["docs", "linear"])
        #expect(chosen.mcpServerCount == 2)
        #expect(chosen.notes == [LaunchWording.removedServers(1)])

        let none = Self.plan(Self.preset(servers: []))
        #expect(none.mcpServerCount == 0)
    }

    @Test("The account instruction, and each reason it falls back", arguments: [
        (LaunchAccount?.none, "opus", LaunchAccountFacts.sample, AgentAccountID?.none, false),
        (.pool, "opus", .sample, nil, false),
        (.pool, "opus", .quietPool, nil, true),
        (.named(AgentAccountID("work")), "opus", .sample, AgentAccountID("work"), false),
        (.named(AgentAccountID("solo")), "opus", .sample, nil, true),
        (.named(AgentAccountID("left")), "opus", .sample, nil, true),
        (.named(AgentAccountID("work")), "opus", .projectChose, nil, true),
        (.named(AgentAccountID("work")), "gateway:abliterated", .sample, nil, false),
    ])
    func account(
        account: LaunchAccount?, model: String, accounts: LaunchAccountFacts, expected: AgentAccountID?, noted: Bool
    ) {
        var facts = Self.facts
        facts.accounts = accounts
        let made = Self.plan(Self.preset(.claudeCode, model: model, account: account), facts: facts)
        #expect(made.orders.first?.account == expected)
        #expect(!made.notes.isEmpty == noted)
    }

    @Test("Another harness has no account to choose")
    func accountIsClaudeOnly() {
        let made = Self.plan(Self.preset(.codex, model: "gpt-5.5", account: .named(AgentAccountID("work"))))
        #expect(made.orders.first?.account == nil)
    }

    @Test("Each problem that stops a launch is a sentence", arguments: [
        (AgentKind.grok, "grok-4", Optional(LaunchWording.notInstalled(.grok))),
        (.kilo, "gateway:abliterated", nil),
        (.kilo, "gateway:missing", LaunchWording.gatewayLacks("missing")),
        (.codex, "gpt-9", LaunchWording.modelNotOffered("gpt-9", on: .codex)),
        (.codex, "gpt-5.5", nil),
        (.codex, "", nil),
        (.claudeCode, "some-new-claude", nil),
    ])
    func problems(backend: AgentKind, model: String, expected: String?) {
        let made = Self.plan(Self.preset(backend, model: model))
        #expect(made.problems == (expected.map { [$0] } ?? []))
        #expect(made.canStart == (expected == nil))
    }

    @Test("A gateway model with the gateway off cannot start")
    func gatewayOff() {
        var off = Self.facts
        off.gateway = LaunchGatewayFacts(isRunning: false)
        #expect(Self.plan(Self.preset(), facts: off).problems == [LaunchWording.gatewayOff("gateway:abliterated")])
    }

    @Test("Facts nobody gathered check nothing")
    func unknownFacts() {
        let made = Self.plan(Self.preset(.grok, model: "gateway:anything"), facts: LaunchFacts())
        #expect(made.canStart)
    }

    @Test("The skills line, by harness", arguments: [
        (AgentKind.claudeCode, ["review-diff", "superpowers:brainstorming"], "/review-diff /superpowers:brainstorming\nfix the login"),
        (.codex, ["review-diff"], "/review-diff\nfix the login"),
        (.kilo, ["review-diff"], "/review-diff\nfix the login"),
        (.pi, ["browser-use"], "/skill:browser-use\nfix the login"),
        (.pi, ["skill:browser-use"], "/skill:browser-use\nfix the login"),
        (.native, ["browser-use"], "Use the skill at /skills/browser-use/SKILL.md: Drive a browser\nfix the login"),
        (.claudeCode, [], "fix the login"),
    ])
    func skills(backend: AgentKind, skills: [String], expected: String) {
        let model = backend == .codex ? "gpt-5.5" : "opus"
        #expect(Self.plan(Self.preset(backend, model: model, skills: skills)).orders.first?.prompt == expected)
    }

    @Test("A skill the built-in agent cannot find is left out, with a note")
    func missingNativeSkill() {
        let made = Self.plan(Self.preset(.native, model: "", skills: ["nowhere"]), prompt: "")
        #expect(made.orders.first?.prompt == "")
        #expect(made.notes == [LaunchWording.missingSkills(["nowhere"], on: .native)])
    }
}

extension LaunchFacts {
    static let allowanceFree = LaunchFacts()
    static let roomForTwo = LaunchFacts(allowance: .running(limit: 8), started: 6)
}

extension LaunchAccountFacts {
    static let sample = LaunchAccountFacts(
        members: [AgentAccountID("work"), AgentAccountID("home")],
        names: [AgentAccountID("work"): "Work", AgentAccountID("home"): "Home", AgentAccountID("solo"): "Solo"],
        poolPicks: true
    )
    static let quietPool = LaunchAccountFacts(names: sample.names, poolPicks: false)
    static let projectChose = LaunchAccountFacts(
        projectAccount: "Work", members: sample.members, names: sample.names, poolPicks: true
    )
}

extension LaunchPlanTests {
    @Test("An agent's start with a named preset takes its servers, skills and base branch, on the harness that runs")
    func extrasForAnAgentStart() throws {
        let preset = Self.preset(.pi, servers: [Self.docs.id], skills: ["browser-use"], base: "release")
        let same = LaunchPlan.extras(of: preset, running: .pi, repo: Self.repo, prompt: "Fix it", facts: Self.facts)
        #expect(same.baseBranch == "release")
        #expect(same.prompt.hasSuffix("Fix it"))
        #expect(same.prompt.contains("browser-use"))
        let selection = try #require(same.mcpSelection)
        #expect(selection.uses(Self.docs))
        #expect(!selection.uses(Self.github))

        let plain = LaunchPlan.extras(
            of: Self.preset(.pi), running: .pi, repo: Self.repo, prompt: "Fix it", facts: Self.facts
        )
        #expect(plain == LaunchExtras(prompt: "Fix it", baseBranch: nil, mcpSelection: nil, account: nil, notes: []))

        let other = LaunchPlan.extras(
            of: Self.preset(.claudeCode, model: "opus", account: .pool, servers: [Self.docs.id]),
            running: .kilo, repo: Self.repo, prompt: "Fix it", facts: Self.facts
        )
        #expect(other.account == nil)
        #expect(other.mcpSelection?.uses(Self.docs) == true)

        let chosen = WorkspaceStartPreset.apply(preset, to: WorkspaceStartChoice())
        #expect(chosen.preset == preset.id)
        #expect(WorkspaceStartPreset.apply(nil, to: WorkspaceStartChoice()).preset == nil)
    }
}
