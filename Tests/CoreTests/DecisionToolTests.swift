import Foundation
import Testing
@testable import Core

@Suite("decision tools", .tags(.persistence), .scratchDirectory)
struct DecisionToolTests {
    private static let options: JSONValue = .array([
        .object(["label": .string("Squash"), "description": .string("One commit")]),
        .string("Merge"),
    ])

    private func json(_ result: BridgeToolResult) throws -> JSONValue {
        let text = BridgeWorkspaceQuote.json(inside: result.text) ?? result.text
        return try #require(JSONValue.parse(text))
    }

    private func request(_ name: String, _ arguments: [String: JSONValue]) -> MCPRequest {
        MCPRequest(id: .number(1), method: name, params: .object(arguments))
    }

    private func ask(_ identity: BridgeIdentity, store: Store, question: String = "Squash or merge?") async throws -> DecisionID {
        let asked = await DecisionAskTool().call(
            request("decision_ask", ["question": .string(question), "options": Self.options]), as: identity, store: store
        )
        #expect(!asked.isError, "\(asked.text)")
        return DecisionID(try #require(try json(asked)["decision_id"]?.stringValue))
    }

    private func answer(
        _ id: DecisionID, _ option: JSONValue, as identity: BridgeIdentity, store: Store, counter: DeliveryCounter
    ) async -> BridgeToolResult {
        await DecisionAnswerTool { await counter.deliver($0) }.call(
            request("decision_answer", ["decision": .string(id.rawValue), "option": option]), as: identity, store: store
        )
    }

    @Test("the asker's three are workspace only, list and answer are both roles, all answer for themselves")
    func registration() {
        let workspace = Set(BridgeToolbox.standard.tools(for: .workspace).map(\.name))
        let owner = Set(BridgeToolbox.standard.tools(for: .owner).map(\.name))
        for name in ["decision_ask", "decision_status", "decision_withdraw", "decision_list"] {
            #expect(workspace.contains(name))
        }
        #expect(owner.contains("decision_list"))
        #expect(!owner.contains("decision_ask"))
        #expect(!owner.contains("decision_withdraw"))
        let answering = DecisionAnswerTool { _ in .refused("") }
        #expect(answering.roles == [.workspace, .owner])
        for name in ["decision_ask", "decision_status", "decision_withdraw", "decision_list", "decision_answer"] {
            #expect(BridgeToolApproval.selfApproved.contains(name))
        }
    }

    @Test("a worker asks, sees it in its status, and the decision is open")
    func askAndStatus() async throws {
        let fixture = try await OrchestrationFixture.make("decision-ask")
        let worker = BridgeIdentity(sessionID: fixture.workerChat.id, workspaceID: fixture.worker.id, role: .workspace)
        let id = try await ask(worker, store: fixture.store)
        let status = await DecisionStatusTool().call(request("decision_status", [:]), as: worker, store: fixture.store)
        let rows = try json(status)["decisions"]?.arrayValue ?? []
        #expect(rows.count == 1)
        #expect(rows.first?["state"] == .string("open"))
        #expect(rows.first?["options"]?.arrayValue?.first?["description"] == .string("One commit"))
        let one = await DecisionStatusTool().call(
            request("decision_status", ["decision": .string(String(id.rawValue.prefix(8)))]), as: worker, store: fixture.store
        )
        #expect(try json(one)["decision_id"] == .string(id.rawValue))
        let none = await DecisionAskTool().call(
            request("decision_ask", ["question": .string("q"), "options": .array([.string("one")])]), as: worker, store: fixture.store
        )
        #expect(none.isError)
        let owner = await DecisionAskTool().call(
            request("decision_ask", ["question": .string("q"), "options": Self.options]), as: .owner, store: fixture.store
        )
        #expect(owner.isError)
    }

    @Test("a workspace cannot answer its own decision or another's, and an orchestrator only its workers'")
    func answerRoles() async throws {
        let fixture = try await OrchestrationFixture.make("decision-roles")
        let store = fixture.store
        var lead = fixture.lead
        lead.isOrchestrator = true
        _ = try await store.upsert(lead)
        let worker = BridgeIdentity(sessionID: fixture.workerChat.id, workspaceID: fixture.worker.id, role: .workspace)
        let id = try await ask(worker, store: store)
        let counter = DeliveryCounter()

        let own = await answer(id, .integer(1), as: worker, store: store, counter: counter)
        #expect(own.isError)
        #expect(own.text == DecisionRefusal.unknown(id.rawValue).sentence)

        let sibling = try await store.upsert(Workspace(
            repoID: fixture.repo.id, name: "Sibling", branch: "s", path: TestScratch.unique("sib"), baseBranch: "main",
            origin: .agent(parentWorkspaceID: fixture.lead.id, spawnToolUseID: "s2")
        ))
        let siblingChat = try await store.upsert(Session(workspaceID: sibling.id, title: "Sibling"))
        let siblingAgent = BridgeIdentity(sessionID: siblingChat.id, workspaceID: sibling.id, role: .workspace)
        #expect(await answer(id, .integer(1), as: siblingAgent, store: store, counter: counter).isError)
        let listed = await DecisionListTool().call(request("decision_list", [:]), as: siblingAgent, store: store)
        #expect(try json(listed)["count"] == .integer(0))

        let stranger = try await store.upsert(Workspace(
            repoID: fixture.repo.id, name: "Stranger", branch: "x", path: TestScratch.unique("x"), baseBranch: "main"
        ))
        let strangerChat = try await store.upsert(Session(workspaceID: stranger.id, title: "Stranger"))
        let strangerID = try await ask(
            BridgeIdentity(sessionID: strangerChat.id, workspaceID: stranger.id, role: .workspace), store: store, question: "Not yours"
        )
        #expect(await answer(strangerID, .integer(1), as: fixture.leadIdentity, store: store, counter: counter).isError)

        let leadList = await DecisionListTool().call(request("decision_list", [:]), as: fixture.leadIdentity, store: store)
        #expect(leadList.text.contains(BridgeUntrustedText.opening))
        let leadRows = try json(leadList)["decisions"]?.arrayValue ?? []
        #expect(leadRows.map { $0["decision_id"] } == [.string(id.rawValue)])

        let answered = await answer(id, .string("merge"), as: fixture.leadIdentity, store: store, counter: counter)
        #expect(!answered.isError, "\(answered.text)")
        #expect(try json(answered)["answer"]?["by"] == .string("lead"))
        #expect(try json(answered)["answer"]?["option_label"] == .string("Merge"))
        let sent = try #require(await counter.sent.first)
        #expect(sent.source.workspaceID == fixture.lead.id)
        #expect(sent.replySessionID == fixture.workerChat.id)
        #expect(await counter.sent.count == 1)
        #expect(await answer(id, .integer(1), as: .owner, store: store, counter: counter).isError)
        #expect(await counter.sent.count == 1)
    }

    @Test("a workspace that is not an orchestrator answers none, even for a workspace it started")
    func plainLeadAnswersNone() async throws {
        let fixture = try await OrchestrationFixture.make("decision-plain-lead")
        let store = fixture.store
        var lead = fixture.lead
        lead.isOrchestrator = false
        _ = try await store.upsert(lead)
        let worker = BridgeIdentity(sessionID: fixture.workerChat.id, workspaceID: fixture.worker.id, role: .workspace)
        let id = try await ask(worker, store: store)
        let counter = DeliveryCounter()

        let listed = await DecisionListTool().call(request("decision_list", [:]), as: fixture.leadIdentity, store: store)
        #expect(try json(listed)["count"] == .integer(0))
        let refused = await answer(id, .integer(1), as: fixture.leadIdentity, store: store, counter: counter)
        #expect(refused.isError)
        #expect(refused.text == DecisionRefusal.unknown(id.rawValue).sentence)
        #expect(await counter.sent.isEmpty)
        #expect(!(await answer(id, .integer(1), as: .owner, store: store, counter: counter).isError))
    }

    @Test("the owner lists and answers in its own profile and sees nothing of another")
    func ownerProfile() async throws {
        let world = try await ProfileScopeWorld.make("decision-owner")
        let here = try await ask(world.homeAgent, store: world.store, question: "Here?")
        let far = try await ask(world.farAgent, store: world.store, question: "Far away?")
        let listed = await DecisionListTool().call(request("decision_list", [:]), as: .owner, store: world.store)
        let rows = try json(listed)["decisions"]?.arrayValue ?? []
        #expect(rows.map { $0["decision_id"] } == [.string(here.rawValue)])
        #expect(!listed.text.contains("Far away?"))
        #expect(rows.first?["workspace"] == .string(world.homeWorkspace.name))

        let counter = DeliveryCounter()
        let refused = await answer(far, .integer(1), as: .owner, store: world.store, counter: counter)
        #expect(refused.text == DecisionRefusal.unknown(far.rawValue).sentence)
        let shown = await DecisionListTool().call(request("decision_list", ["decision": .string(far.rawValue)]), as: .owner, store: world.store)
        #expect(shown.text == DecisionRefusal.unknown(far.rawValue).sentence)

        let done = await answer(here, .integer(2), as: .owner, store: world.store, counter: counter)
        #expect(!done.isError, "\(done.text)")
        #expect(await counter.sent.first?.source == .ownerClient)
        let closed = await DecisionListTool().call(request("decision_list", ["include_closed": .bool(true)]), as: .owner, store: world.store)
        #expect(try json(closed)["decisions"]?.arrayValue?.first?["state"] == .string("answered"))
        let open = await DecisionListTool().call(request("decision_list", [:]), as: .owner, store: world.store)
        #expect(try json(open)["count"] == .integer(0))
    }

    @Test("a workspace withdraws only its own open decisions, and an archived chat's decision is withdrawn")
    func withdraw() async throws {
        let world = try await ProfileScopeWorld.make("decision-withdraw")
        let here = try await ask(world.homeAgent, store: world.store)
        let far = try await ask(world.farAgent, store: world.store)
        let refused = await DecisionWithdrawTool().call(
            request("decision_withdraw", ["decision": .string(far.rawValue)]), as: world.homeAgent, store: world.store
        )
        #expect(refused.text == DecisionRefusal.unknown(far.rawValue).sentence)
        let withdrawn = await DecisionWithdrawTool().call(
            request("decision_withdraw", ["decision": .string(here.rawValue)]), as: world.homeAgent, store: world.store
        )
        #expect(try json(withdrawn)["state"] == .string("withdrawn"))
        let again = await DecisionWithdrawTool().call(
            request("decision_withdraw", ["decision": .string(here.rawValue)]), as: world.homeAgent, store: world.store
        )
        #expect(again.isError)

        var farWorkspace = world.farWorkspace
        farWorkspace.state = .archived
        _ = try await world.store.upsert(farWorkspace)
        await DecisionTidy.withdrawOrphans(in: world.store)
        #expect(await DecisionBook.decision(far, in: world.store)?.state.word == "withdrawn")
    }
}
