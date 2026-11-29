import Foundation
import Testing
@testable import Core

@Suite("Archiving idle workspaces")
struct IdleArchiveTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let clean = IdleArchive.Facts(
        localWork: LocalWork(hasUpstream: true), commitsAheadOfBase: 3, hasLiveChat: false, hasQueuedMessages: false
    )

    private func workspace(idleDays: Double, pinned: Bool = false) -> Workspace {
        var workspace = Workspace(
            repoID: RepoID("r"), name: "fjord", branch: "b", path: "/tmp/fjord", baseBranch: "main",
            lastActivityAt: now.addingTimeInterval(-idleDays * 86_400)
        )
        workspace.pinned = pinned
        return workspace
    }

    @Test("off keeps everything, and the days are bounded")
    func off() {
        #expect(IdleArchive().verdict(for: workspace(idleDays: 400), facts: clean, now: now) == .keep(.recentlyActive))
        #expect(IdleArchive(days: 0).days == nil)
        #expect(IdleArchive(days: 99_999).days == 3_650)
    }

    @Test("a clean, pushed workspace idle for long enough is archived, and every reason to keep one wins")
    func verdicts() {
        let policy = IdleArchive(days: 14)
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: clean, now: now) == .archive)
        #expect(policy.verdict(for: workspace(idleDays: 13), facts: clean, now: now) == .keep(.recentlyActive))
        #expect(policy.verdict(for: workspace(idleDays: 15, pinned: true), facts: clean, now: now) == .keep(.pinned))
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: clean, now: now, isOnScreen: true) == .keep(.onScreen))
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: nil, now: now) == .keep(.unreadableTree))
        var facts = clean
        facts.hasLiveChat = true
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: facts, now: now) == .keep(.liveChat))
        facts = clean
        facts.hasQueuedMessages = true
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: facts, now: now) == .keep(.queuedMessages))
        facts = clean
        facts.localWork = LocalWork(untrackedFiles: 1)
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: facts, now: now) == .keep(.uncommitted))
        facts.localWork = LocalWork(unpushedCommits: 2, hasUpstream: true)
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: facts, now: now) == .keep(.unpushed))
        facts.localWork = LocalWork(hasUpstream: false)
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: facts, now: now) == .keep(.neverPushed))
        facts.commitsAheadOfBase = 0
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: facts, now: now) == .archive)
        facts.commitsAheadOfBase = nil
        #expect(policy.verdict(for: workspace(idleDays: 15), facts: facts, now: now) == .keep(.unreadableTree))
    }

    @Test("the sweep's notice names what it archived")
    func notice() {
        #expect(IdleArchiveSweep(archived: [], refused: ["x"]).notice == nil)
        let notice = IdleArchiveSweep(archived: ["a", "b", "c", "d"], refused: []).notice ?? ""
        #expect(notice.contains("4 idle workspaces"))
        #expect(notice.contains("1 more"))
        #expect(IdleArchive.footer(wouldArchive: []).contains("Nothing would be archived now"))
    }
}

@Suite("Idle workspaces against real worktrees", .tags(.persistence, .git, .subprocess), .scratchDirectory)
struct IdleArchiveWorktreeTests {
    private func seed(_ name: String, store: Store, repo: Repo, prepare: (TempRepo) async throws -> Void = { _ in }) async throws -> Workspace {
        let tree = try await TempRepo()
        try await prepare(tree)
        return try await store.upsert(Workspace(
            repoID: repo.id, name: name, branch: "main", path: tree.path, baseBranch: "main",
            lastActivityAt: Date().addingTimeInterval(-30 * 86_400)
        ))
    }

    @Test("a clean tree is offered, a dirty one and a branch with unpushed commits are kept, and the tool says why")
    func preview() async throws {
        let store = try makeTestStore("idle-archive")
        let repo = try await store.upsert(Repo(name: "billing", path: TestScratch.unique("billing")))
        let quiet = try await seed("quiet", store: store, repo: repo)
        let dirty = try await seed("dirty", store: store, repo: repo) { try $0.write("scratch.txt", "x") }
        let ahead = try await seed("ahead", store: store, repo: repo) { tree in
            _ = try await Git.check(["checkout", "-q", "-b", "topic"], in: tree.path)
            try tree.write("new.txt", "y")
            _ = try await Git.check(["add", "new.txt"], in: tree.path)
            _ = try await Git.check(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "c"], in: tree.path)
        }

        let rows = try await IdleArchive(days: 7).preview(store: store)
        let verdicts = Dictionary(uniqueKeysWithValues: rows.map { ($0.workspace.id, $0.verdict) })
        #expect(verdicts[quiet.id] == .archive)
        #expect(verdicts[dirty.id] == .keep(.uncommitted))
        #expect(verdicts[ahead.id] == .keep(.neverPushed))
        #expect(try await IdleArchive().preview(store: store).isEmpty)

        let tool = WorkspaceCleanupTool { IdleArchiveSweep(archived: ["quiet"], refused: []) }
        let previewed = await tool.call(
            MCPRequest(id: .integer(1), method: WorkspaceCleanupTool.name, params: .object(["days": .integer(7)])),
            as: .owner, store: store
        )
        #expect(previewed.text.contains("uncommitted changes"))
        let refusedRun = await tool.call(
            MCPRequest(id: .integer(2), method: WorkspaceCleanupTool.name, params: .object(["run": .bool(true)])),
            as: .owner, store: store
        )
        #expect(refusedRun.isError)
        try await IdleArchive(days: 7).save(to: store)
        #expect(await IdleArchive.load(from: store) == IdleArchive(days: 7))
        let ran = await tool.call(
            MCPRequest(id: .integer(3), method: WorkspaceCleanupTool.name, params: .object(["run": .bool(true)])),
            as: .owner, store: store
        )
        #expect(!ran.isError)
        #expect(ran.text.contains("quiet"))
        #expect(!WorkspaceCleanupTool { nil }.roles.contains(.workspace))

        let session = try await store.upsert(Session(workspaceID: quiet.id))
        let agent = BridgeIdentity(sessionID: session.id, workspaceID: quiet.id, role: .workspace)
        let dispatch = BridgeDispatch(store: store, identity: agent, toolbox: BridgeToolbox(handlers: [tool]))
        let listed = await dispatch.respond(to: MCPRequest(id: .integer(4), method: "tools/list"))
        let listing = listed?.line() ?? ""
        #expect(!listing.contains(WorkspaceCleanupTool.name))
        let called = await dispatch.respond(to: MCPRequest(
            id: .integer(5), method: "tools/call",
            params: .object(["name": .string(WorkspaceCleanupTool.name), "arguments": .object(["run": .bool(true)])])
        ))
        let answer = called?.line() ?? ""
        #expect(answer.contains("has no tool called"))
    }
}
