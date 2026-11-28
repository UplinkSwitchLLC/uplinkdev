import Foundation
import Testing
@testable import Core

@Suite("queue tools", .tags(.persistence), .scratchDirectory)
struct QueueToolsTests {
    private func request(_ tool: String, _ arguments: [String: JSONValue]) -> MCPRequest {
        MCPRequest(id: .number(1), method: tool, params: .object(arguments))
    }

    private func rig(_ label: String, leadMode: PermissionMode = .acceptEdits, orchestrator: Bool = true) async throws -> (QueueRig, BridgeIdentity) {
        let hour = Calendar.current.component(.hour, from: QueueClock().now)
        let closed = QueueWindow(startHour: (hour + 2) % 24, endHour: (hour + 3) % 24)
        let rig = try await QueueRig.make(label, settings: QueueSettings(window: closed))
        let lead = try await rig.store.upsert(Workspace(
            repoID: rig.repo.id, name: "lead", branch: "b/lead", path: TestScratch.unique("lead"), baseBranch: "main",
            isOrchestrator: orchestrator
        ))
        let chat = try await rig.store.upsert(Session(workspaceID: lead.id, title: "Lead", agentKind: .claudeCode, permissionMode: leadMode))
        try await OrchestratorUnaskedCommands.turn(false, for: chat, in: rig.store)
        return (rig, BridgeIdentity(sessionID: chat.id, workspaceID: lead.id, role: .workspace))
    }

    @Test("the owner adds a task with a draft request; it is queued as asked")
    func owner() async throws {
        let (rig, _) = try await rig("tool-owner")
        let runner = rig.runner
        let answer = await QueueAddTool { runner }.call(request("queue_add", [
            "project": .string("ember"), "prompt": .string("Fix it"), "verify": .object(["command": .string("make test")]),
            "max_retries": .integer(9), "open_pull_request": .bool(true), "permission_mode": .string("bypassPermissions"),
        ]), as: .owner, store: rig.store)
        #expect(!answer.isError, "\(answer.text)")
        let task = try #require(await rig.runner.snapshot().queue.tasks.first)
        #expect(task.openPullRequest)
        #expect(task.maxRetries == 5)
        #expect(task.verification?.command == "make test")
        #expect(task.permissionCeiling == nil)
        #expect(task.addedBy == nil)
    }

    @Test("a workspace that is not an orchestrator is refused")
    func notOrchestrator() async throws {
        let (rig, lead) = try await rig("tool-plain", orchestrator: false)
        let runner = rig.runner
        let answer = await QueueAddTool { runner }.call(request("queue_add", ["prompt": .string("x")]), as: lead, store: rig.store)
        #expect(answer.isError)
        #expect(answer.text == QueueOrder.workspaceRefusal)
    }

    @Test("an orchestrator adds in its own project, capped by its own mode, and may not publish")
    func orchestrator() async throws {
        let (rig, lead) = try await rig("tool-orchestrator")
        let runner = rig.runner
        let tool = QueueAddTool { runner }
        let wide = await tool.call(request("queue_add", ["prompt": .string("x"), "permission_mode": .string("bypassPermissions")]), as: lead, store: rig.store)
        #expect(wide.isError)
        #expect(wide.text.contains("more permission than you have"))
        let publish = await tool.call(request("queue_add", ["prompt": .string("x"), "open_pull_request": .bool(true)]), as: lead, store: rig.store)
        #expect(publish.text == QueueOrder.publishRefusal)
        let fine = await tool.call(request("queue_add", ["prompt": .string("x"), "permission_mode": .string("plan")]), as: lead, store: rig.store)
        #expect(!fine.isError, "\(fine.text)")
        let task = try #require(await rig.runner.snapshot().queue.tasks.first)
        #expect(task.projectID == rig.repo.id)
        #expect(task.permissionCeiling == .acceptEdits)
        #expect(task.addedBy == lead.workspaceID)
        #expect(!task.openPullRequest)

        let listed = await QueueListTool { runner }.call(request("queue_list", [:]), as: lead, store: rig.store)
        #expect(listed.text.contains(task.id.rawValue))
        let cancelled = await QueueCancelTool { runner }.call(request("queue_cancel", ["task": .string(task.id.rawValue)]), as: lead, store: rig.store)
        #expect(!cancelled.isError)
        #expect(await rig.state(task) == .cancelled)
    }

    @Test("an orchestrator allowed to run commands unasked may queue any mode")
    func unasked() async throws {
        let (rig, lead) = try await rig("tool-unasked")
        let chatID = try #require(lead.sessionID)
        let chat = try #require(try await rig.store.session(id: chatID))
        try await OrchestratorUnaskedCommands.turn(true, for: chat, in: rig.store)
        let runner = rig.runner
        let answer = await QueueAddTool { runner }.call(request("queue_add", ["prompt": .string("x"), "permission_mode": .string("bypassPermissions")]), as: lead, store: rig.store)
        #expect(!answer.isError, "\(answer.text)")
        #expect(await rig.runner.snapshot().queue.tasks.first?.permissionCeiling == nil)
    }

    @Test("a workspace sees and cancels only the tasks it added")
    func others() async throws {
        let (rig, lead) = try await rig("tool-others")
        _ = await rig.runner.add(QueuedTask(id: QueuedTaskID("owners"), projectID: rig.repo.id, prompt: "owner's"))
        let runner = rig.runner
        let listed = await QueueListTool { runner }.call(request("queue_list", [:]), as: lead, store: rig.store)
        #expect(!listed.text.contains("owners"))
        let cancel = await QueueCancelTool { runner }.call(request("queue_cancel", ["task": .string("owners")]), as: lead, store: rig.store)
        #expect(cancel.isError)
    }

    @Test("workspace_run from a Codex chat that is not in bypass is refused, and allowed in bypass")
    func codexRun() async throws {
        let fixture = try await OrchestrationFixture.make("run-codex", workerPath: TestScratch.unique("w"))
        try await fixture.store.update(sessionID: fixture.leadChat.id) { $0.agentKind = .codex; $0.permissionMode = .auto }
        let run = request("workspace_run", ["workspace": .string(fixture.worker.id.rawValue), "command": .string("true")])
        let refused = await WorkspaceRunTool().call(run, as: fixture.leadIdentity, store: fixture.store)
        #expect(refused.text == WorkspaceRunConsent.refusal(.codex))
        try await fixture.store.update(sessionID: fixture.leadChat.id) { $0.permissionMode = .bypassPermissions }
        let allowed = await WorkspaceRunTool().call(run, as: fixture.leadIdentity, store: fixture.store)
        #expect(allowed.text != WorkspaceRunConsent.refusal(.codex))
    }
}
