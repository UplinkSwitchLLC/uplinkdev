import Foundation
import Testing
@testable import Core

@Suite("workspace_start choices", .tags(.persistence), .scratchDirectory)
struct WorkspaceStartChoiceTests {
    @Test(
        "a child is never wider than its caller, except under the owner's client or an unasked orchestrator",
        arguments: [
            (PermissionMode.plan, ChildPermissionCeiling.Authority.chat(.plan), true),
            (.acceptEdits, .chat(.plan), false),
            (.bypassPermissions, .chat(.plan), false),
            (.plan, .chat(.acceptEdits), true),
            (.auto, .chat(.acceptEdits), true),
            (.autoReview, .chat(.auto), true),
            (.bypassPermissions, .chat(.acceptEdits), false),
            (.bypassPermissions, .chat(.bypassPermissions), true),
            (.bypassPermissions, .ownersClient, true),
            (.bypassPermissions, .unaskedOrchestrator, true),
            (.plan, .ownersClient, true),
        ]
    )
    func ceiling(requested: PermissionMode, authority: ChildPermissionCeiling.Authority, allowed: Bool) {
        #expect(ChildPermissionCeiling.allows(requested, on: .claudeCode, under: authority) == allowed)
        #expect((ChildPermissionCeiling.refusal(requested, on: .claudeCode, under: authority) == nil) == allowed)
    }

    @Test("plan asked of Codex is its read only mode, which a plan caller may not exceed")
    func planOnCodex() {
        #expect(!ChildPermissionCeiling.allows(.plan, on: .codex, under: .chat(.plan)))
        #expect(ChildPermissionCeiling.allows(.plan, on: .codex, under: .chat(.acceptEdits)))
    }

    private let presets = ModelPresetList(presets: [
        ModelPreset(name: "Deep Codex", model: "gpt-5.5", effort: "xhigh", backend: .codex, permissionMode: .acceptEdits),
        ModelPreset(name: "Pi gateway", model: "gateway:p/big", effort: "", backend: .pi, permissionMode: .plan),
    ])

    @Test("a preset is found by name, folding case, and an unknown one lists the saved names")
    func presetLookup() throws {
        let found = try WorkspaceStartPreset.find("deep codex", in: presets).get()
        #expect(found.model == "gpt-5.5")
        guard case .failure(let trouble) = WorkspaceStartPreset.find("nope", in: presets) else {
            Issue.record("an unknown preset was found")
            return
        }
        #expect(trouble.sentence.contains("'Deep Codex'") && trouble.sentence.contains("'Pi gateway'"))
    }

    @Test("explicit arguments win over a preset's fields, and another harness drops its model and effort")
    func presetOverrides() {
        let codex = presets.presets[0]
        let taken = WorkspaceStartPreset.apply(codex, to: WorkspaceStartChoice())
        #expect(taken == WorkspaceStartChoice(
            agent: .codex, model: "gpt-5.5", effort: "xhigh", permissionMode: .acceptEdits, preset: codex.id
        ))

        let overridden = WorkspaceStartPreset.apply(codex, to: WorkspaceStartChoice(model: "gpt-5", permissionMode: .plan))
        #expect(overridden.model == "gpt-5" && overridden.effort == "xhigh" && overridden.permissionMode == .plan)

        let moved = WorkspaceStartPreset.apply(codex, to: WorkspaceStartChoice(agent: .pi))
        #expect(moved.agent == .pi && moved.model == nil && moved.effort == nil && moved.permissionMode == .acceptEdits)
        #expect(moved.note?.contains("is for Codex") == true)
    }

    @Test("a listed model is taken, an unlisted one passes on the two harnesses that list on request, and is refused elsewhere")
    func modelCheck() {
        let listed = [AgentModel(id: "gpt-5.5", displayName: "GPT"), AgentModel(id: "gateway:p/big", displayName: "big")]
        #expect(WorkspaceModelCheck.check(requested: "gateway:p/big", on: .codex, listed: listed) == .listed(listed[1]))
        guard case .refused(let sentence) = WorkspaceModelCheck.check(requested: "gpt-9", on: .codex, listed: listed) else {
            Issue.record("an unlisted Codex model was not refused")
            return
        }
        #expect(sentence.contains("gpt-5.5, gateway:p/big"))
        let custom = WorkspaceModelCheck.check(requested: "my-agent::gateway:p/big", on: .custom, listed: [])
        #expect(custom == .unlisted("my-agent::gateway:p/big", note: WorkspaceModelCheck.unlistedNote("my-agent::gateway:p/big", on: .custom)))
        guard case .unlisted(let model, _) = WorkspaceModelCheck.check(requested: "anthropic/x", on: .openCode, listed: []) else {
            Issue.record("an unlisted OpenCode model was refused")
            return
        }
        #expect(model == "anthropic/x")
        #expect(WorkspaceModelCheck.check(requested: nil, on: .pi, listed: []) == .noneAvailable)
    }

    private final class Recorder: @unchecked Sendable {
        var orders: [AgentWorkspaceOrder] = []
        var note: String?

        func tool() -> WorkspaceStartTool {
            WorkspaceStartTool { [self] order, _, _, _ in
                orders.append(order)
                return StartedWorkspaceSummary(
                    workspaceID: WorkspaceID("w-new"), name: "new", branch: "b/new", path: "/tmp/w-new", note: note
                )
            }
        }
    }

    private func fixture(mode: PermissionMode, orchestrates: Bool = false, unasked: Bool = false) async throws
        -> (Store, BridgeIdentity) {
        let store = try makeTestStore("choice")
        let repo = try await store.upsert(Repo(name: "ember", path: "/tmp/ember", defaultBranch: "main"))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "lead", branch: "b/lead", path: "/tmp/ember-lead", baseBranch: "main"
        ))
        if orchestrates { _ = try await store.setOrchestrator(true, workspaceID: workspace.id) }
        try await OrchestratorUnaskedCommands.save(unasked, repoID: repo.id, to: store)
        let session = try await store.upsert(Session(workspaceID: workspace.id, title: "Chat", permissionMode: mode))
        try await presets.save(to: store)
        return (store, BridgeIdentity(sessionID: session.id, workspaceID: workspace.id, role: .workspace))
    }

    private func call(_ tool: WorkspaceStartTool, _ arguments: [String: JSONValue], _ identity: BridgeIdentity, _ store: Store) async
        -> BridgeToolResult {
        var with = arguments
        with["prompt"] = .string("do the thing")
        return await tool.call(
            MCPRequest(id: .number(1), method: "workspace_start", params: .object(with)), as: identity, store: store
        )
    }

    @Test("effort, permission mode, a gateway model and a custom agent's model reach the order intact")
    func argumentsReachTheOrder() async throws {
        let (store, identity) = try await fixture(mode: .acceptEdits)
        let recorder = Recorder()
        let first = await call(recorder.tool(), [
            "agent": .string("codex"), "model": .string("gateway:p/big"), "effort": .string("high"),
            "permission_mode": .string("plan"),
        ], identity, store)
        #expect(!first.isError)
        let second = await call(recorder.tool(), [
            "agent": .string("custom"), "model": .string("my-agent::gateway:p/big"),
        ], identity, store)
        #expect(!second.isError)
        #expect(recorder.orders.map(\.model) == ["gateway:p/big", "my-agent::gateway:p/big"])
        #expect(recorder.orders.first?.effort == "high")
        #expect(recorder.orders.first?.permissionMode == .plan)
        #expect(recorder.orders.last?.agent == .custom)
    }

    @Test("a preset fills the order and the start's own note reaches the answer")
    func presetFillsTheOrder() async throws {
        let (store, identity) = try await fixture(mode: .acceptEdits)
        let recorder = Recorder()
        recorder.note = "unlisted note"
        let result = await call(recorder.tool(), ["preset": .string("Deep Codex"), "effort": .string("low")], identity, store)
        #expect(!result.isError)
        let order = try #require(recorder.orders.first)
        #expect(order.agent == .codex && order.model == "gpt-5.5" && order.effort == "low")
        #expect(order.permissionMode == .acceptEdits)
        #expect(result.text.contains("unlisted note"))
    }

    @Test("a wider mode is refused for a chat, allowed for an unasked orchestrator and for the owner's client")
    func ceilingAtTheTool() async throws {
        let (store, identity) = try await fixture(mode: .acceptEdits)
        let recorder = Recorder()
        let refused = await call(recorder.tool(), ["permission_mode": .string("bypassPermissions")], identity, store)
        #expect(refused.isError && refused.text.contains("more permission than you have"))
        #expect(recorder.orders.isEmpty)

        let (lead, leadIdentity) = try await fixture(mode: .acceptEdits, orchestrates: true, unasked: true)
        let allowed = await call(recorder.tool(), ["permission_mode": .string("bypassPermissions")], leadIdentity, lead)
        #expect(!allowed.isError)

        let owner = await call(recorder.tool(), [
            "project": .string("ember"), "permission_mode": .string("bypassPermissions"),
        ], .owner, lead)
        #expect(!owner.isError)
        #expect(recorder.orders.map(\.permissionMode) == [.bypassPermissions, .bypassPermissions])

        let bogus = await call(recorder.tool(), ["permission_mode": .string("yolo")], identity, store)
        #expect(bogus.isError && bogus.text.contains("not a permission mode"))
        let unknownPreset = await call(recorder.tool(), ["preset": .string("nope")], identity, store)
        #expect(unknownPreset.isError && unknownPreset.text.contains("no saved preset"))
    }
}
