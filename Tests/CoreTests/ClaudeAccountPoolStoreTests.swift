import Testing
import Foundation
@testable import Core

@Suite("The Claude account pool against a store", .tags(.persistence), .scratchDirectory)
struct ClaudeAccountPoolStoreTests {
    private let now = PoolFixture.now

    private func account(_ name: String, in store: Store) async throws -> AgentAccountHome {
        let path = TestScratch.unique("accounts") + "/" + name
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let row = AgentAccountRow(id: AgentAccountID(name), provider: .claudeCode, directory: path)
        try await store.add(row)
        return AgentAccountHome(row)
    }

    private func newChat(in store: Store) async throws -> (Session, Workspace) {
        let repo = try await store.upsert(Repo(name: "r", path: TestScratch.unique("repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "w", branch: "feature/w",
            path: TestScratch.unique("worktree"), baseBranch: "main"
        ))
        return (try await store.upsert(Session(workspaceID: workspace.id)), workspace)
    }

    private func resolve(_ workspace: Workspace, in store: Store) async throws -> AgentAccountResolution {
        try await AgentAccountResolver.resolve(
            workspaceID: workspace.id, repoID: workspace.repoID, store: store, defaults: [AccountFixture.defaultClaude]
        )
    }

    @Test func aNewChatLandsOnTheLeastUsedMemberAndALimitMovesItToAnother() async throws {
        let store = try makeTestStore("pool-store")
        let busy = try await account("busy", in: store)
        let quiet = try await account("quiet", in: store)
        var pool = PoolFixture.pool([busy, quiet])
        pool.rotation = .automatic
        let quotas = [PoolFixture.quota(busy.id, 0.6), PoolFixture.quota(quiet.id, 0.2)]
        let (chat, workspace) = try await newChat(in: store)

        let resolution = try await resolve(workspace, in: store)
        let base = try resolution.launchHome(for: .claudeCode)
        #expect(base == AccountFixture.defaultClaude)
        guard case .picks(let homes) = pool.placement(
            session: chat, choice: resolution.choice(for: .claudeCode), launch: resolution.launch(for: .claudeCode),
            holder: resolution.holder, standings: resolution.standings
        ) else {
            Issue.record("a new chat in a pool of two should be picked for")
            return
        }
        let picked = pool.pick(
            from: ClaudeAccountPool.candidates(
                homes, quotas: quotas, activity: try await ClaudeAccountPool.activeWorkspaces(in: store), at: now
            ),
            at: now
        )
        #expect(picked == quiet)

        let settlement = AgentSessionSettlement.decide(session: chat, account: picked, purpose: .sending)
        try await AgentSessionRecord.write(
            settlement, session: chat.id, account: picked, standings: resolution.standings, in: store
        )
        let recorded = try #require(try await store.session(id: chat.id))
        #expect(recorded.accountID == quiet.id)
        #expect(pool.kept(session: recorded, resolution: try await resolve(workspace, in: store)) == quiet)

        try await store.appendNext(
            sessionID: chat.id, kind: .user,
            payload: Data(#"{"type":"user","message":{"role":"user","content":"carry on"}}"#.utf8)
        )
        try await store.appendNext(
            sessionID: chat.id, kind: .assistantText, payload: Data(try fixtureLines("claude-usage-limit.ndjson")[1].utf8)
        )
        let end = try await ClaudeAccountPool.readTurnEnd(sessionID: chat.id, in: store)
        #expect(end == ClaudeAccountPool.TurnEnd(cause: .usageLimit, cliReset: PoolFixture.cliReset))
        pool.settle(end, succeeded: true, on: quiet.id, quotas: quotas, at: now)
        #expect(pool.cooldown(of: quiet.id, at: now)?.source == .cli)

        let after = try await resolve(workspace, in: store)
        let move = pool.decideMove(after: ClaudeAccountPool.Stop(
            cause: end.cause, session: recorded, account: quiet.id,
            choice: after.choice(for: .claudeCode).reason, holder: after.holder,
            candidates: ClaudeAccountPool.candidates(
                pool.memberHomes(of: after.holder, among: after.standings), quotas: quotas, activity: [:], at: now
            ),
            standings: after.standings, now: now
        ))
        let target = try #require(move.target)
        #expect(target == busy)

        let restart = try AgentTurnRestart.decide(AgentTurnRestart.Input(
            isWorkspaceArchiving: false, session: recorded, resolution: .resolved(pool.kept(session: recorded, resolution: after)),
            target: target, isTurnInFlight: false, switchRefusal: nil, usesInteractiveTerminal: false,
            keepsProjectChoice: true
        )).get()
        #expect(restart.steps == [.switchAgent])
        let moved = try await AgentSwitch.retireAndSwitch(
            runner: nil, store: store, sessionID: chat.id,
            controls: ComposerControls(model: recorded.model, effort: recorded.effort, agentKind: .claudeCode),
            account: restart.destination, standings: after.standings
        )
        #expect(moved.accountID == busy.id)
        #expect(try await store.agentAccountChoices().repos[workspace.repoID] == nil)

        let reading = try await store.lastTurnReading(
            sessionID: chat.id, agent: .claudeCode, newestSeq: try await store.nextSeq(sessionID: chat.id) - 1
        )
        let decision = InterruptedTurnResume.decide(InterruptedTurnResume.Facts(
            origin: .providerSwitch, cause: reading.cause, hasOwnerTurn: reading.hasOwnerTurn,
            outcome: AgentSwitch.Outcome(written: true, queueSettled: true), stopsAtStart: 0, stopsNow: 0,
            queue: try await store.pendingDeliveries(sessionID: chat.id)
        ))
        #expect(decision == .queue(InterruptedTurnResume.instruction))
        try await store.enqueueDelivery(InterruptedTurnResume.delivery(for: chat.id))
        #expect(try await store.pendingDeliveries(sessionID: chat.id).map(\.kind) == [.interruptedTurnResume])

        let reread = try #require(try await store.session(id: chat.id))
        #expect(pool.kept(session: reread, resolution: try await resolve(workspace, in: store)) == busy)
        #expect(pool.cooldown(of: quiet.id, at: now) != nil)
        #expect(pool.cooldown(of: busy.id, at: now) == nil)
    }

    @Test func aProjectThatChoseItsAccountIsNotPickedFor() async throws {
        let store = try makeTestStore("pool-store")
        let first = try await account("first", in: store)
        let second = try await account("second", in: store)
        let pool = PoolFixture.pool([first, second])
        let (chat, workspace) = try await newChat(in: store)
        try await store.chooseAgentAccount(ChosenAgentAccount(second), forRepo: workspace.repoID)

        let resolution = try await resolve(workspace, in: store)

        #expect(pool.placement(
            session: chat, choice: resolution.choice(for: .claudeCode), launch: resolution.launch(for: .claudeCode),
            holder: resolution.holder, standings: resolution.standings
        ) == .resolved)
        #expect(try resolution.launchHome(for: .claudeCode) == second)
    }

    @Test func activeWorkspacesCountTheRunningChatsOnEachAccount() async throws {
        let store = try makeTestStore("pool-store")
        let first = try await account("first", in: store)
        let (idle, workspace) = try await newChat(in: store)
        var running = Session(workspaceID: workspace.id)
        running.apply(.turnStarted)
        running.accountID = first.id
        _ = try await store.upsert(running)
        try await store.update(sessionID: idle.id, accountID: first.id)

        #expect(try await ClaudeAccountPool.activeWorkspaces(in: store) == [first.id: 1])
    }
}
