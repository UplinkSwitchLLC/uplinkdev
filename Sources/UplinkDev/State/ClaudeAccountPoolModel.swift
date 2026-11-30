import Foundation
import Observation
import Core

@MainActor
@Observable
final class ClaudeAccountPoolModel {
    private(set) var pool = ClaudeAccountPool()
    private(set) var activity: [AgentAccountID: Int] = [:]
    private(set) var failure: String?

    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var picked: [SessionID: AgentAccountID] = [:]

    func load(store: Store?) async {
        guard let store, !isLoaded else { return }
        pool = await ClaudeAccountPool.load(from: store)
        isLoaded = true
    }

    func adoptSeededPool(holder: ProfileID, store: Store?) async {
        guard let seeded = PreviewScenario.AgentSettings.seeded()?.pool, pool == ClaudeAccountPool() else { return }
        pool = seeded.pool(holder: holder, at: Date())
        await save(store: store)
    }

    func refreshActivity(store: Store?) async {
        if let seeded = PreviewScenario.AgentSettings.seeded()?.pool {
            if seeded.activity != activity { activity = seeded.activity }
            return
        }
        guard let store, let read = try? await ClaudeAccountPool.activeWorkspaces(in: store) else { return }
        if read != activity { activity = read }
    }

    func dismissFailure() {
        failure = nil
    }

    func setMember(_ account: AgentAccountID, _ isMember: Bool, of holder: ProfileID, store: Store?) async {
        await change(store: store) { $0.set(account, member: isMember, of: holder) }
    }

    func setAutoPick(_ isOn: Bool, store: Store?) async {
        await change(store: store) { $0.autoPick = isOn }
    }

    func setRotation(_ rotation: ClaudeAccountPool.Rotation, store: Store?) async {
        await change(store: store) { $0.rotation = rotation }
    }

    func panel(
        in profile: ProfileID, book: AgentAccountChoiceBook, standings: [AgentAccountStanding], at now: Date
    ) -> ClaudeAccountPoolPanel {
        ClaudeAccountPoolPanel.make(
            pool: pool, in: profile, book: book, standings: standings, activity: activity, now: now
        )
    }

    func seat(
        for session: Session,
        resolution: AgentAccountResolution,
        base: AgentAccountHome?,
        quotas: [AgentQuota],
        store: Store?
    ) async -> AgentAccountHome? {
        await load(store: store)
        let placement = pool.placement(
            session: session,
            choice: resolution.choice(for: ClaudeAccountPool.provider),
            launch: resolution.launch(for: ClaudeAccountPool.provider),
            holder: resolution.holder,
            standings: resolution.standings
        )
        switch placement {
        case .resolved:
            return base
        case .keeps(let home):
            return home
        case .picks(let homes):
            await refreshActivity(store: store)
            let now = Date()
            let candidates = ClaudeAccountPool.candidates(
                homes, quotas: quotas,
                activity: ClaudeAccountPool.counting(picked, besides: session.id, into: activity), at: now
            )
            guard let home = pool.pick(from: candidates, earlier: picked[session.id], at: now) else { return base }
            picked[session.id] = home.id
            await save(store: store)
            return home
        }
    }

    func settleTurn(
        of session: Session, on account: AgentAccountID?, succeeded: Bool, quotas: [AgentQuota], store: Store?
    ) async -> TurnStopCause? {
        guard session.agentKind == ClaudeAccountPool.provider, let account, let store else { return nil }
        await load(store: store)
        guard let end = try? await ClaudeAccountPool.readTurnEnd(sessionID: session.id, in: store) else { return nil }
        if pool.settle(end, succeeded: succeeded, on: account, quotas: quotas, at: Date()) { await save(store: store) }
        return end.cause
    }

    func move(
        after cause: TurnStopCause,
        of session: Session,
        on account: AgentAccountID,
        resolution: AgentAccountResolution,
        quotas: [AgentQuota],
        store: Store?,
        unattended: Bool = false
    ) async -> ClaudeAccountPool.Move {
        await refreshActivity(store: store)
        let now = Date()
        let homes = pool.memberHomes(of: resolution.holder, among: resolution.standings)
        var deciding = pool
        deciding.rotation = QueueLimit.rotation(pool.rotation, isQueuedTask: unattended, movesOnLimit: unattended)
        return deciding.decideMove(after: ClaudeAccountPool.Stop(
            cause: cause,
            session: session,
            account: account,
            choice: resolution.choice(for: ClaudeAccountPool.provider).reason,
            holder: resolution.holder,
            candidates: ClaudeAccountPool.candidates(homes, quotas: quotas, activity: activity, at: now),
            standings: resolution.standings,
            now: now
        ))
    }

    private func change(store: Store?, _ edit: (inout ClaudeAccountPool) -> Void) async {
        await load(store: store)
        edit(&pool)
        await save(store: store)
    }

    private func save(store: Store?) async {
        guard let store else {
            failure = "The account pool could not be saved, because the database is not open."
            return
        }
        do {
            try await pool.save(to: store)
            failure = nil
        } catch {
            failure = "The account pool could not be saved: \(error.readableMessage)"
        }
    }
}
