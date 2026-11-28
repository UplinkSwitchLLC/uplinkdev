import Foundation
import Testing
@testable import Core

@Suite("workspace_status", .tags(.persistence, .git), .scratchDirectory)
struct WorkspaceStatusToolTests {
    private func call(_ tool: WorkspaceStatusTool, _ arguments: [String: JSONValue], as identity: BridgeIdentity, store: Store)
        async -> BridgeToolResult {
        await tool.call(MCPRequest(id: .number(1), method: "workspace_status", params: .object(arguments)), as: identity, store: store)
    }

    private func answer(_ result: BridgeToolResult) throws -> JSONValue {
        let text = BridgeWorkspaceQuote.json(inside: result.text) ?? result.text
        return try #require(JSONValue.parse(text))
    }

    static let askLine = """
        {"type":"control_request","request_id":"req-bash",\
        "request":{"subtype":"can_use_tool","tool_name":"Bash","display_name":"Bash","tool_use_id":"toolu_1",\
        "input":{"command":"make deploy","description":"make deploy"}}}
        """

    @Test("one answer carries the chats, the last turn, the ask, the queue, the tree and the pull request")
    func assembles() async throws {
        let path = try await ScratchGit.repository("status")
        let fixture = try await OrchestrationFixture.make("status", workerPath: path)
        let store = fixture.store
        try await store.appendNext(
            sessionID: fixture.workerChat.id, kind: .result,
            payload: OrchestrationRows.result(subtype: "error_max_turns", isError: true, turns: 7)
        )
        try await store.update(sessionID: fixture.workerChat.id) { $0.costUSD = 1.25 }
        try await store.appendPermissionAsk(
            sessionID: fixture.workerChat.id,
            ask: try #require(PermissionAsk.decode(payload: Data(Self.askLine.utf8)))
        )
        _ = try await store.enqueueDelivery(Delivery(targetSessionID: fixture.workerChat.id, kind: .owner, body: "and then"))
        let pullRequest = PullRequest(number: 12, title: "Totals", url: "https://example.invalid/12", state: "OPEN")
        let tool = WorkspaceStatusTool { _, _ in pullRequest }

        let result = await call(tool, ["workspace": .string(fixture.worker.id.rawValue)], as: fixture.leadIdentity, store: store)
        #expect(!result.isError)
        #expect(result.text.contains(BridgeUntrustedText.opening))
        let json = try answer(result)
        #expect(json["state"]?.stringValue == "active")
        #expect(json["queued_messages"]?.intValue == 1)
        #expect(json["cost_usd"]?.doubleValue == 1.25)
        let tree = try #require(json["tree"])
        #expect(tree["files"]?.intValue == 2)
        #expect(tree["additions"]?.intValue == 3)
        #expect(tree["deletions"]?.intValue == 1)
        #expect(tree["ahead"]?.intValue == 1)
        #expect(tree["behind"]?.intValue == 0)
        #expect(tree["dirty"]?.boolValue == true)
        let chat = try #require(json["chats"]?.arrayValue?.first)
        #expect(chat["agent"]?.stringValue == "pi")
        #expect(chat["model"]?.stringValue == "gateway:p/big")
        #expect(chat["turns"]?.intValue == 1)
        #expect(chat["last_turn"]?["subtype"]?.stringValue == "error_max_turns")
        #expect(chat["last_turn"]?["stop_cause"]?.stringValue == "other")
        #expect(chat["last_turn"]?["num_turns"]?.intValue == 7)
        #expect(chat["waiting_on"]?["kind"]?.stringValue == "permission")
        #expect(chat["waiting_on"]?["tool"]?.stringValue == "Bash")
        #expect(json["pull_request"]?["number"]?.intValue == 12)
        #expect(json["updated_at"]?.stringValue != nil)
    }

    @Test("its own workspace comes back as plain JSON, and a worktree not on disk says so instead of a tree")
    func ownAndGone() async throws {
        let fixture = try await OrchestrationFixture.make("status-own")
        let tool = WorkspaceStatusTool { _, _ in
            Issue.record("the forge was asked about a worktree that is not on disk")
            return nil
        }
        let result = await call(tool, [:], as: fixture.leadIdentity, store: fixture.store)
        #expect(!result.isError)
        #expect(!result.text.contains(BridgeUntrustedText.opening))
        let json = try answer(result)
        #expect(json["tree"] == nil)
        #expect(json["tree_note"]?.stringValue?.contains("not on disk") == true)
        #expect(json["pull_request"] == nil)
    }

    @Test("it is self-approved, served to both roles, and in the standard toolbox")
    func served() {
        #expect(BridgeToolApproval.selfApproved.contains("workspace_status"))
        #expect(BridgeToolbox.standard.handler(named: "workspace_status", for: .workspace) != nil)
        #expect(BridgeToolbox.standard.handler(named: "workspace_status", for: .owner) != nil)
    }
}
