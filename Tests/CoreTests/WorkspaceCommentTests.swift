import Foundation
import Testing
@testable import Core

@Suite("A workspace's one line comment", .tags(.persistence), .scratchDirectory)
struct WorkspaceCommentTests {
    private func seed() async throws -> (Store, Workspace, Workspace, Session) {
        let store = try makeTestStore("workspace-comment")
        let repo = try await store.upsert(Repo(name: "billing", path: TestScratch.unique("billing")))
        let fjord = try await store.upsert(Workspace(
            repoID: repo.id, name: "fjord", branch: "b1", path: TestScratch.unique("fjord"), baseBranch: "main"
        ))
        let skerry = try await store.upsert(Workspace(
            repoID: repo.id, name: "skerry", branch: "b2", path: TestScratch.unique("skerry"), baseBranch: "main"
        ))
        let session = try await store.upsert(Session(workspaceID: fjord.id))
        return (store, fjord, skerry, session)
    }

    private func call(_ arguments: [String: JSONValue], as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await WorkspaceCommentTool().call(
            MCPRequest(id: .integer(1), method: WorkspaceCommentTool.name, params: .object(arguments)), as: identity, store: store
        )
    }

    @Test("a comment is one line, cut to its limit, and empty clears it")
    func cleaning() {
        #expect(WorkspaceComment.cleaned("  waiting\non review  ") == "waiting on review")
        let long = WorkspaceComment.cleaned(String(repeating: "a", count: 300))
        #expect(long.count == WorkspaceComment.maximumLength)
        #expect(long.hasSuffix("\u{2026}"))
        #expect(WorkspaceComment.cleaned(" \n ").isEmpty)
    }

    @Test("set, replace, clear, prune a deleted workspace's comment, and concurrent writers all land")
    func book() async throws {
        let (store, fjord, skerry, _) = try await seed()
        try await WorkspaceCommentBook.set("first", for: fjord.id, by: .owner, in: store)
        try await WorkspaceCommentBook.set("second", for: fjord.id, by: .agent, in: store)
        #expect(await WorkspaceCommentBook.comment(for: fjord.id, in: store)?.text == "second")
        #expect(await WorkspaceCommentBook.comment(for: fjord.id, in: store)?.by == .agent)
        try await WorkspaceCommentBook.set("", for: fjord.id, by: .owner, in: store)
        #expect(await WorkspaceCommentBook.comment(for: fjord.id, in: store) == nil)

        try await WorkspaceCommentBook.set("stray", for: WorkspaceID("gone"), by: .owner, in: store)
        await withTaskGroup(of: Void.self) { group in
            for (index, id) in [fjord.id, skerry.id].enumerated() {
                group.addTask { _ = try? await WorkspaceCommentBook.set("n\(index)", for: id, by: .owner, in: store) }
            }
        }
        let all = await WorkspaceCommentBook.all(in: store)
        #expect(all.count == 2)
        #expect(all[WorkspaceID("gone")] == nil)
        #expect(await WorkspaceCommentBook.comment(for: WorkspaceID("gone"), in: store) == nil)
    }

    @Test("a workspace comments on itself only, the owner on any by name, and status carries it")
    func tool() async throws {
        let (store, fjord, skerry, session) = try await seed()
        let agent = BridgeIdentity(sessionID: session.id, workspaceID: fjord.id, role: .workspace)
        #expect(!(await call(["text": .string("waiting on review of !34")], as: agent, store: store)).isError)
        #expect(await WorkspaceCommentBook.comment(for: fjord.id, in: store)?.by == .agent)
        let reaching = await call(["text": .string("x"), "workspace": .string(skerry.id.rawValue)], as: agent, store: store)
        #expect(reaching.isError)
        #expect(await WorkspaceCommentBook.comment(for: skerry.id, in: store) == nil)

        #expect(!(await call(["text": .string("owner note"), "workspace": .string("skerry")], as: .owner, store: store)).isError)
        #expect(await WorkspaceCommentBook.comment(for: skerry.id, in: store)?.by == .owner)
        #expect(await call([:], as: .owner, store: store).isError)

        let status = try await WorkspaceStatusReport.assemble(fjord, project: nil, store: store, pullRequest: nil)
        #expect(status["comment"]?["text"] == .string("waiting on review of !34"))
        let listed = await WorkspaceListTool().call(
            MCPRequest(id: .integer(2), method: "workspace_list", params: .object([:])), as: .owner, store: store
        )
        #expect(listed.text.contains(BridgeUntrustedText.opening))
        #expect(listed.text.contains("owner note"))
    }

    @Test("the command line names it comment, with the text as the rest of the line")
    func verb() throws {
        let line = try UplinkCommandParser.parse(["comment", "fjord", "blocked", "on", "keys"]).get()
        #expect(line.command == .call(tool: "workspace_comment", tokens: ["fjord", "blocked", "on", "keys"], positional: ["workspace", "text"]))
    }
}
