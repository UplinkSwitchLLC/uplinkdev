import Foundation
import Testing
@testable import Core

struct WorkspaceArchiveSafetyTests {
    @Test("a quiet workspace has nothing to object to")
    func quiet() async throws {
        let (store, workspace) = try await fixture()
        try await store.upsert(Session(workspaceID: workspace.id, title: "Finished"))
        #expect(await WorkspaceArchiveSafety.objection(to: workspace, excusing: nil, store: store) == nil)
    }

    @Test("the asking chat's own turn is the call in flight rather than work at risk")
    func asksAreExcused() async throws {
        let (store, workspace) = try await fixture()
        var asking = Session(workspaceID: workspace.id, title: "Asking")
        asking.state = .running
        asking = try await store.upsert(asking)

        #expect(await WorkspaceArchiveSafety.objection(
            to: workspace, excusing: asking.id, store: store
        ) == nil)

        let objection = await WorkspaceArchiveSafety.objection(
            to: workspace, excusing: nil, store: store
        )
        #expect(objection?.contains("An agent is running") == true)
    }

    @Test("another chat running or waiting objects even to the chat that is asking",
          arguments: [SessionState.running, .waiting])
    func anotherAgent(_ state: SessionState) async throws {
        let (store, workspace) = try await fixture()
        let asking = try await store.upsert(Session(workspaceID: workspace.id, title: "Asking"))
        var other = Session(workspaceID: workspace.id, title: "Crew member")
        other.state = state
        try await store.upsert(other)
        let objection = await WorkspaceArchiveSafety.objection(
            to: workspace, excusing: asking.id, store: store
        )
        #expect(objection?.contains("An agent is running") == true)
    }

    @Test("a queued message is never excused, not even the asking chat's own")
    func queuedMessages() async throws {
        let (store, workspace) = try await fixture()
        var asking = Session(workspaceID: workspace.id, title: "Asking")
        asking.state = .running
        asking = try await store.upsert(asking)
        try await store.enqueueDelivery(Delivery(targetSessionID: asking.id, body: "One more thing"))
        let objection = await WorkspaceArchiveSafety.objection(
            to: workspace, excusing: asking.id, store: store
        )
        #expect(objection?.contains("queued messages") == true)
    }

    @Test("setup still running objects whoever is asking")
    func setupRunning() async throws {
        let (store, workspace) = try await fixture()
        var preparing = workspace
        preparing.setupState = .running
        preparing = try await store.upsert(preparing)
        let asking = try await store.upsert(Session(workspaceID: preparing.id, title: "Asking"))
        let objection = await WorkspaceArchiveSafety.objection(
            to: preparing, excusing: asking.id, store: store
        )
        #expect(objection?.contains("setup is still running") == true)
    }

    @Test("a chat busy in another workspace is not this workspace's problem")
    func otherWorkspacesAreIgnored() async throws {
        let (store, workspace) = try await fixture()
        let elsewhere = try await store.upsert(Workspace(
            repoID: workspace.repoID, name: "Elsewhere", branch: "elsewhere",
            path: "/tmp/archive-safety-elsewhere", baseBranch: "main"
        ))
        var busy = Session(workspaceID: elsewhere.id, title: "Busy elsewhere")
        busy.state = .running
        try await store.upsert(busy)
        #expect(await WorkspaceArchiveSafety.objection(to: workspace, excusing: nil, store: store) == nil)
    }

    @Test("an interrupted rewind objects in our own words, and not because git refused anything")
    func interruptedRewindObjects() async throws {
        let (store, workspace) = try await fixture()
        let asking = try await store.upsert(Session(workspaceID: workspace.id, title: "Asking"))
        try await store.saveCheckpointRewind(CheckpointRewind(
            checkpoint: TurnCheckpoint(
                sessionID: asking.id, startSeq: 1, before: GitSnapshot(sessionID: asking.id)
            ),
            recovery: nil,
            restoringFiles: false
        ))

        let objection = await WorkspaceArchiveSafety.objection(
            to: workspace, excusing: asking.id, store: store
        )

        #expect(objection == "Resolve the interrupted rewind before removing or archiving this workspace.")
        #expect(objection == WorkspaceError.recoveryPending.description)
    }

    @Test("a workspace whose activity could not be read objects in our own words, rather than passing")
    func unreadableActivityObjects() async throws {
        let (store, workspace) = try await fixture()
        _ = try SQLiteDatabase(path: store.path).run("DROP TABLE sessions")

        let objection = await WorkspaceArchiveSafety.objection(
            to: workspace, excusing: nil, store: store
        )

        #expect(objection == "UplinkDev could not check this workspace's activity. "
            + "Nothing was archived; try again shortly.")
    }

    @Test("the orchestrator objects to being archived, by name")
    func orchestrator() async throws {
        let (store, workspace) = try await fixture()
        try await store.setOrchestrator(true, workspaceID: workspace.id)
        let objection = await WorkspaceArchiveSafety.objection(to: workspace, excusing: nil, store: store)
        #expect(objection == OrchestratorRole.archiveObjection(to: try #require(try await store.workspace(id: workspace.id))))
        #expect(objection != nil)
    }

    @Test("a waiting canvas comment does not refuse an archive, and a waiting message still does")
    func commentsDoNotObject() async throws {
        let (store, workspace) = try await fixture()
        let chat = try await store.upsert(Session(workspaceID: workspace.id, title: "Chat"))
        try await store.enqueueDelivery(Delivery(targetSessionID: chat.id, kind: .canvasComment, body: "look"))
        #expect(await WorkspaceArchiveSafety.objection(to: workspace, excusing: nil, store: store) == nil)

        try await store.enqueueDelivery(Delivery(targetSessionID: chat.id, body: "typed"))
        let objection = await WorkspaceArchiveSafety.objection(to: workspace, excusing: nil, store: store)
        #expect(objection?.contains("queued messages") == true)
    }

    private func fixture() async throws -> (Store, Workspace) {
        let store = try makeTestStore("archive-safety")
        let repo = try await store.upsert(Repo(name: "Archive safety", path: "/tmp/archive-safety"))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "Finished review", branch: "review",
            path: "/tmp/archive-safety-review", baseBranch: "main"
        ))
        return (store, workspace)
    }
}
