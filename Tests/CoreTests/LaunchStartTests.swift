import Foundation
import Testing
@testable import Core

@Suite("Starting a launch preset", .tags(.git), .scratchDirectory)
struct LaunchStartTests {
    @Test("A preset's MCP choice, written for a new workspace, is what the hub hands that workspace")
    func mcpSelectionReadsBack() async throws {
        let store = try makeTestStore("launch-mcp")
        try await LaunchPlanTests.hub.save(to: store)
        let preset = LaunchPlanTests.preset(servers: [LaunchPlanTests.docs.id, LaunchPlanTests.linear.id])
        let plan = LaunchPlan.make(
            preset: preset, repo: LaunchPlanTests.repo, prompt: "", facts: LaunchFacts(hub: await MCPHub.load(from: store))
        )
        let order = try #require(plan.orders.first)
        try await #require(order.mcpSelection).save(for: order.id, to: store)

        #expect(await MCPHub.servers(for: order.id, in: store).map(\.name) == ["docs", "linear"])
        #expect(await MCPHub.servers(for: WorkspaceID("other"), in: store).map(\.name) == ["github", "docs"])
    }

    @Test("Four worktrees from one preset start at once, each with its own chat and the account it was told")
    func startsFourQuickly() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        let store = try makeTestStore("launch-four")
        let manager = WorkspaceManager(store: store)
        let registered = try await manager.addRepository(at: repo.path)
        let account = AgentAccountID("work")
        try await store.add(AgentAccountRow(id: account, provider: .claudeCode, directory: repo.path + "-account", label: "Work"))

        var facts = LaunchFacts()
        facts.accounts = LaunchAccountFacts(members: [account], names: [account: "Default"], poolPicks: true)
        let plan = LaunchPlan.make(
            preset: LaunchPlanTests.preset(.claudeCode, model: "opus", account: .named(account), count: 4),
            repo: registered, prompt: "Tidy the readme", facts: facts
        )
        #expect(plan.orders.count == 4)

        let clock = ContinuousClock()
        let began = clock.now
        let started = try await withThrowingTaskGroup(of: StartedWorkspace.self) { group in
            for order in plan.orders {
                group.addTask {
                    try await manager.start(WorkspaceStartRequest(
                        id: order.id, repo: registered, prompt: order.prompt, origin: .user,
                        baseBranch: order.baseBranch, name: order.name, controls: order.controls,
                        account: order.account
                    ))
                }
            }
            var all: [StartedWorkspace] = []
            for try await one in group { all.append(one) }
            return all
        }
        let elapsed = clock.now - began
        FileHandle.standardError.write(Data("launch: 4 worktrees started in \(elapsed)\n".utf8))

        #expect(started.count == 4)
        #expect(Set(started.map(\.workspace.branch)).count == 4)
        for one in started {
            #expect(FileManager.default.fileExists(atPath: one.workspace.path))
            #expect(one.session?.accountID == account)
            #expect(one.session?.model == "opus")
        }
        #expect(elapsed < .seconds(20))
    }
}
