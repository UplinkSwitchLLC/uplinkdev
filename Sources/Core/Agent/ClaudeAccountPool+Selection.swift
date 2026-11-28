import Foundation

extension ClaudeAccountPool {
    public struct Candidate: Sendable, Equatable {
        public let home: AgentAccountHome
        public let usage: Double?
        public let activeWorkspaces: Int

        public init(home: AgentAccountHome, usage: Double?, activeWorkspaces: Int) {
            self.home = home
            self.usage = usage
            self.activeWorkspaces = activeWorkspaces
        }
    }

    public enum Placement: Sendable, Equatable {
        case resolved
        case keeps(AgentAccountHome)
        case picks([AgentAccountHome])
    }

    public static func holder(of profile: ProfileID?, accounts: ProfileAccounts) -> ProfileID {
        accounts.holder(for: profile ?? .initial)
    }

    public func memberHomes(of holder: ProfileID, among standings: [AgentAccountStanding]) -> [AgentAccountHome] {
        let ids = members(of: holder)
        return AgentAccountChoice.present(in: standings).filter { $0.provider == Self.provider && ids.contains($0.id) }
    }

    public static func usage(of account: AgentAccountID, in quotas: [AgentQuota], at now: Date) -> Double? {
        quotas.filter {
            $0.provider == provider && QuotaHolder(provider: provider, account: $0.account).account == account
                && !$0.hasExpired(at: now)
        }
        .compactMap(\.fraction)
        .max()
    }

    public static func quotaReset(of account: AgentAccountID, in quotas: [AgentQuota], at now: Date) -> Date? {
        let held = quotas.filter {
            $0.provider == provider && QuotaHolder(provider: provider, account: $0.account).account == account
        }
        let future = held.compactMap { quota -> (Date, Bool)? in
            guard let reset = quota.resetsAt, reset > now else { return nil }
            return (reset, (quota.fraction ?? 0) >= 1)
        }
        if let spent = future.filter(\.1).map(\.0).max() { return spent }
        return future.map(\.0).min()
    }

    public static func counting(
        _ picks: [SessionID: AgentAccountID], besides session: SessionID, into activity: [AgentAccountID: Int]
    ) -> [AgentAccountID: Int] {
        var counted = activity
        for (owner, account) in picks where owner != session {
            counted[account, default: 0] += 1
        }
        return counted
    }

    public static func candidates(
        _ homes: [AgentAccountHome], quotas: [AgentQuota], activity: [AgentAccountID: Int], at now: Date
    ) -> [Candidate] {
        homes.map {
            Candidate(home: $0, usage: usage(of: $0.id, in: quotas, at: now), activeWorkspaces: activity[$0.id] ?? 0)
        }
    }

    public func ranked(_ candidates: [Candidate], at now: Date) -> [Candidate] {
        candidates.enumerated()
            .filter { cooldown(of: $0.element.home.id, at: now) == nil }
            .sorted { lhs, rhs in
                let left = (lhs.element.usage ?? 0, lhs.element.activeWorkspaces, pickRank(of: lhs.element.home.id))
                let right = (rhs.element.usage ?? 0, rhs.element.activeWorkspaces, pickRank(of: rhs.element.home.id))
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)
    }

    public mutating func pick(
        from candidates: [Candidate], earlier: AgentAccountID? = nil, at now: Date
    ) -> AgentAccountHome? {
        let ready = ranked(candidates, at: now)
        if let earlier, let kept = ready.first(where: { $0.home.id == earlier }) { return kept.home }
        guard let first = ready.first else { return nil }
        notePick(first.home.id)
        return first.home
    }

    public func placement(
        session: Session,
        choice: AgentAccountChoice,
        launch: AgentAccountLaunch,
        holder: ProfileID,
        standings: [AgentAccountStanding]
    ) -> Placement {
        guard session.agentKind == Self.provider, case .runs = launch, choice.reason != .project else { return .resolved }
        let homes = memberHomes(of: holder, among: standings)
        if let recorded = session.accountID {
            guard recorded != choice.home?.id, let kept = homes.first(where: { $0.id == recorded }) else {
                return .resolved
            }
            return .keeps(kept)
        }
        guard autoPick, choice.reason == .providerDefault, homes.count > 1,
              (session.agentSessionID ?? "").isEmpty, !GatewayModelName.isGateway(session.model)
        else { return .resolved }
        return .picks(homes)
    }

    public func kept(
        session: Session, resolution: AgentAccountResolution
    ) -> AgentAccountHome? {
        let placement = placement(
            session: session, choice: resolution.choice(for: Self.provider),
            launch: resolution.launch(for: Self.provider), holder: resolution.holder,
            standings: resolution.standings
        )
        guard case .keeps(let home) = placement else { return nil }
        return home
    }
}
