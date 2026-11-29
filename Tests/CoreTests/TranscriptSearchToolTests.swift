import Foundation
import Testing
@testable import Core

@Suite("Searching chats over the bridge", .tags(.persistence), .scratchDirectory)
struct TranscriptSearchToolTests {
    private func seed() async throws -> (Store, Workspace, Workspace, Session) {
        let store = try makeTestStore("transcript-search-tool")
        let repo = try await store.upsert(Repo(name: "billing", path: TestScratch.unique("billing")))
        var made: [(Workspace, Session)] = []
        for name in ["fjord", "skerry"] {
            let workspace = try await store.upsert(Workspace(
                repoID: repo.id, name: name, branch: "b-\(name)", path: TestScratch.unique(name), baseBranch: "main"
            ))
            let session = try await store.upsert(Session(workspaceID: workspace.id, title: "Main", model: "opus"))
            try await store.appendNext(
                sessionID: session.id, kind: .assistantText,
                payload: Data("{\"text\":\"the D1 zarquon limit in \(name)\"}".utf8)
            )
            made.append((workspace, session))
        }
        return (store, made[0].0, made[1].0, made[0].1)
    }

    private func call(_ arguments: [String: JSONValue], as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await TranscriptSearchTool().call(
            MCPRequest(id: .integer(1), method: TranscriptSearchTool.name, params: .object(arguments)), as: identity, store: store
        )
    }

    @Test("the owner finds every workspace whose chats match, marked as untrusted, with the matched word picked out")
    func owner() async throws {
        let (store, _, _, _) = try await seed()
        let result = await call(["query": .string("zarquon")], as: .owner, store: store)
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains(BridgeUntrustedText.opening))
        #expect(result.text.contains("fjord"))
        #expect(result.text.contains("skerry"))
        #expect(result.text.contains("«zarquon»"))
        let one = await call(["query": .string("zarquon"), "limit": .integer(1)], as: .owner, store: store)
        #expect(one.text.contains("\"count\" : 1"))
    }

    @Test("a workspace searches only its own chats, and may not name a profile or a project")
    func workspace() async throws {
        let (store, fjord, _, session) = try await seed()
        let identity = BridgeIdentity(sessionID: session.id, workspaceID: fjord.id, role: .workspace)
        let result = await call(["query": .string("zarquon")], as: identity, store: store)
        #expect(result.text.contains("fjord"))
        #expect(!result.text.contains("skerry"))
        let reaching = await call(["query": .string("zarquon"), "profile": .string("all")], as: identity, store: store)
        #expect(reaching.isError)
        let project = await call(["query": .string("zarquon"), "project": .string("billing")], as: identity, store: store)
        #expect(project.isError)
    }

    @Test("an empty query and an unknown project are refused, without repeating stored names")
    func refusals() async throws {
        let (store, _, _, _) = try await seed()
        #expect(await call(["query": .string(" ")], as: .owner, store: store).isError)
        let unknown = await call(["query": .string("zarquon"), "project": .string("nowhere")], as: .owner, store: store)
        #expect(unknown.isError)
        #expect(!unknown.text.contains("billing"))
    }

    @Test("the scope is applied before the index's own limit, so better hits elsewhere cannot hide a workspace's own")
    func scopeBeforeLimit() async throws {
        let (store, fjord, skerry, session) = try await seed()
        let elsewhere = try #require(try await store.sessions(workspaceID: skerry.id).first)
        for index in 0..<30 {
            try await store.appendNext(
                sessionID: elsewhere.id, kind: .assistantText,
                payload: Data("{\"text\":\"zarquon zarquon zarquon \(index)\"}".utf8)
            )
        }
        let scoped = try await store.searchTranscripts("zarquon", limit: 5, within: [fjord.id])
        #expect(scoped.map(\.workspaceID) == [fjord.id])
        #expect(try await store.searchTranscripts("zarquon", within: []).isEmpty)
        let identity = BridgeIdentity(sessionID: session.id, workspaceID: fjord.id, role: .workspace)
        let result = await call(["query": .string("zarquon")], as: identity, store: store)
        #expect(result.text.contains("\(session.id.rawValue):"))
    }

    @Test("the command line names it search, with the query as the rest of the line")
    func verb() throws {
        let line = try UplinkCommandParser.parse(["search", "D1", "limit"]).get()
        #expect(line.command == .call(tool: "transcript_search", tokens: ["D1", "limit"], positional: ["query"]))
    }
}
