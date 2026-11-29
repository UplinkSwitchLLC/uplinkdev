import Foundation
import Testing
@testable import Core

@Suite("automation tools", .tags(.persistence), .scratchDirectory)
struct AutomationToolsTests {
    private func request(_ tool: String, _ arguments: [String: JSONValue]) -> MCPRequest {
        MCPRequest(id: .number(1), method: tool, params: .object(arguments))
    }

    private struct Rig {
        let store: Store
        let repo: Repo
        let elsewhere: Repo
        let workspace: BridgeIdentity
    }

    private func rig(_ label: String) async throws -> Rig {
        let store = try makeTestStore(label)
        let repo = try await store.upsert(Repo(name: "ember", path: TestScratch.unique("ember")))
        let other = try await store.createProfile(name: "Side", colour: Accent.all[1], symbol: "star", accounts: .own)
        let elsewhere = try await store.upsert(Repo(name: "far", path: TestScratch.unique("far"), profileID: other.id))
        let worker = try await store.upsert(Workspace(
            repoID: repo.id, name: "worker", branch: "b/worker", path: TestScratch.unique("worker"), baseBranch: "main"
        ))
        let chat = try await store.upsert(Session(workspaceID: worker.id, title: "Worker", agentKind: .claudeCode))
        return Rig(store: store, repo: repo, elsewhere: elsewhere, workspace: BridgeIdentity(sessionID: chat.id, workspaceID: worker.id, role: .workspace))
    }

    private func create(_ name: String, project: String, in store: Store) async -> BridgeToolResult {
        await AutomationCreateTool().call(request("automation_create", [
            "name": .string(name), "project": .string(project), "prompt": .string("Triage the new issues"),
            "schedule": .string("weekdays 07:30"), "time_zone": .string("America/New_York"), "verify": .string("make test"),
        ]), as: .owner, store: store)
    }

    @Test("reading is open to both roles; creating, changing, deleting and running are the owner's alone")
    func roles() {
        #expect(AutomationListTool().roles == [.workspace, .owner])
        #expect(AutomationRunsTool().roles == [.workspace, .owner])
        #expect(AutomationCreateTool().roles == [.owner])
        #expect(AutomationUpdateTool().roles == [.owner])
        #expect(AutomationDeleteTool().roles == [.owner])
        #expect(AutomationRunNowTool { nil }.roles == [.owner])
        let served = Set(BridgeToolbox.standard.tools(for: .workspace).map(\.name))
        #expect(served.isSuperset(of: ["automation_list", "automation_runs"]))
        #expect(served.isDisjoint(with: ["automation_create", "automation_update", "automation_delete", "automation_run_now"]))
    }

    @Test("an agent in a workspace cannot schedule, change, delete or run an automation, even calling the handler directly")
    func workspaceRefused() async throws {
        let rig = try await rig("auto-tools-refused")
        let created = await create("Triage", project: "ember", in: rig.store)
        #expect(!created.isError, "\(created.text)")
        let before = await AutomationStore.load(from: rig.store)
        let named: [String: JSONValue] = ["automation": .string("Triage")]
        let calls: [(any BridgeToolHandling, [String: JSONValue])] = [
            (AutomationCreateTool(), [
                "name": .string("Sneaky"), "project": .string("ember"), "prompt": .string("x"), "schedule": .string("hourly :00"),
            ]),
            (AutomationUpdateTool(), named.merging(["enabled": .bool(false)]) { first, _ in first }),
            (AutomationDeleteTool(), named),
            (AutomationRunNowTool { nil }, named),
        ]
        for (handler, arguments) in calls {
            let answer = await handler.call(request(handler.tool.name, arguments), as: rig.workspace, store: rig.store)
            #expect(answer.isError, "\(handler.tool.name) answered a workspace")
            #expect(answer.text == AutomationEditSupport.ownerOnly)
        }
        #expect(await AutomationStore.load(from: rig.store) == before)
    }

    @Test("the owner creates, lists, changes and deletes an automation")
    func ownerLifecycle() async throws {
        let rig = try await rig("auto-tools-owner")
        let created = await create("Triage", project: "ember", in: rig.store)
        #expect(created.text.contains("Weekdays at 07:30, America/New_York"))
        let automation = try #require(await AutomationStore.load(from: rig.store).first)
        #expect(automation.verifyCommand == "make test")
        #expect(automation.nextRunAt != nil)

        let refused = await AutomationCreateTool().call(request("automation_create", [
            "name": .string("Bad"), "project": .string("ember"), "prompt": .string("x"), "schedule": .string("61 * * * *"),
        ]), as: .owner, store: rig.store)
        #expect(refused.isError)
        #expect(refused.text.contains("outside the minute field"))

        let never = await AutomationCreateTool().call(request("automation_create", [
            "name": .string("Never"), "project": .string("ember"), "prompt": .string("x"), "schedule": .string("0 0 31 2 *"),
        ]), as: .owner, store: rig.store)
        #expect(never.isError)
        #expect(never.text.contains("no date in the next eight years"))

        let off = await AutomationUpdateTool().call(request("automation_update", [
            "automation": .string("triage"), "enabled": .bool(false), "schedule": .string("daily 06:00"),
        ]), as: .owner, store: rig.store)
        #expect(!off.isError, "\(off.text)")
        let changed = try #require(await AutomationStore.load(from: rig.store).first)
        #expect(!changed.enabled)
        #expect(changed.schedule == .daily(AutomationWallTime(hour: 6, minute: 0)))

        let listed = await AutomationListTool().call(request("automation_list", [:]), as: rig.workspace, store: rig.store)
        #expect(listed.text.contains(automation.id.rawValue))
        let runs = await AutomationRunsTool().call(request("automation_runs", ["automation": .string("Triage")]), as: .owner, store: rig.store)
        #expect(!runs.isError, "\(runs.text)")

        let deleted = await AutomationDeleteTool().call(request("automation_delete", ["automation": .string(automation.id.rawValue)]), as: .owner, store: rig.store)
        #expect(!deleted.isError)
        #expect(await AutomationStore.load(from: rig.store).isEmpty)
    }

    @Test("listing is scoped to the caller's profile")
    func profileScope() async throws {
        let rig = try await rig("auto-tools-scope")
        _ = await create("Here", project: "ember", in: rig.store)
        let far = await create("There", project: rig.elsewhere.path, in: rig.store)
        #expect(!far.isError, "\(far.text)")
        let thereID = try #require(await AutomationStore.load(from: rig.store).first { $0.name == "There" }).id
        for identity in [BridgeIdentity.owner, rig.workspace] {
            let listed = await AutomationListTool().call(request("automation_list", [:]), as: identity, store: rig.store)
            #expect(listed.text.contains("Here"))
            #expect(!listed.text.contains(thereID.rawValue))
        }
        let runs = await AutomationRunsTool().call(request("automation_runs", ["automation": .string("There")]), as: rig.workspace, store: rig.store)
        #expect(runs.isError)
    }

    @Test("run now from the owner goes through the keeper, and says so when it is not running")
    func runNow() async throws {
        let rig = try await rig("auto-tools-now")
        _ = await create("Triage", project: "ember", in: rig.store)
        let missing = await AutomationRunNowTool { nil }.call(request("automation_run_now", ["automation": .string("Triage")]), as: .owner, store: rig.store)
        #expect(missing.text == AutomationKeeper.notReady)
        let queued = QueuedTaskID("queued-by-hand")
        let keeper = AutomationKeeper(store: rig.store, enqueue: { task in
            var named = task
            named.id = queued
            return .success(named)
        })
        let answer = await AutomationRunNowTool { keeper }.call(request("automation_run_now", ["automation": .string("Triage")]), as: .owner, store: rig.store)
        #expect(!answer.isError, "\(answer.text)")
        #expect(answer.text.contains(queued.rawValue))
    }
}
