import Foundation

extension ClaudeAccountPool {
    public struct OfferSeat: Sendable, Equatable {
        public var current: AgentAccountHome
        public var notices: [MenuBarPanelContent.LimitNotice]
        public var hint: QuotaAccountOffer.PoolHint?

        public init(
            current: AgentAccountHome, notices: [MenuBarPanelContent.LimitNotice], hint: QuotaAccountOffer.PoolHint?
        ) {
            self.current = current
            self.notices = notices
            self.hint = hint
        }

        public var keepsProjectChoice: Bool { hint != nil }
    }

    public struct OfferFacts: Sendable {
        public var session: Session
        public var base: AgentAccountHome
        public var holder: ProfileID
        public var projectChose: Bool
        public var standings: [AgentAccountStanding]
        public var quotas: [AgentQuota]
        public var shown: [MenuBarPanelContent.LimitNotice]
        public var activity: [AgentAccountID: Int]
        public var now: Date

        public init(
            session: Session,
            base: AgentAccountHome,
            holder: ProfileID,
            projectChose: Bool,
            standings: [AgentAccountStanding],
            quotas: [AgentQuota],
            shown: [MenuBarPanelContent.LimitNotice],
            activity: [AgentAccountID: Int],
            now: Date
        ) {
            self.session = session
            self.base = base
            self.holder = holder
            self.projectChose = projectChose
            self.standings = standings
            self.quotas = quotas
            self.shown = shown
            self.activity = activity
            self.now = now
        }
    }

    public static let limitTitle = "Usage limit"

    public func offerSeat(_ facts: OfferFacts) -> OfferSeat {
        let plain = OfferSeat(current: facts.base, notices: facts.shown, hint: nil)
        let session = facts.session
        guard session.agentKind == Self.provider, !facts.projectChose, !GatewayModelName.isGateway(session.model)
        else { return plain }
        let homes = memberHomes(of: facts.holder, among: facts.standings)
        let current = session.accountID.flatMap { id in homes.first { $0.id == id } } ?? facts.base
        guard homes.contains(where: { $0.id == current.id }) else { return plain }
        var notices = current.id == facts.base.id
            ? facts.shown
            : MenuBarPanelContent.limitNotices(
                facts.quotas.filter {
                    $0.provider == Self.provider
                        && QuotaHolder(provider: Self.provider, account: $0.account).account == current.id
                },
                at: facts.now
            )
        if !notices.contains(where: { $0.provider == Self.provider }),
           let cooldown = cooldown(of: current.id, at: facts.now) {
            notices.append(MenuBarPanelContent.LimitNotice(
                provider: Self.provider, title: Self.limitTitle, resetsAt: cooldown.until
            ))
        }
        let others = Self.candidates(
            homes.filter { $0.id != current.id }, quotas: facts.quotas, activity: facts.activity, at: facts.now
        )
        return OfferSeat(
            current: current, notices: notices,
            hint: QuotaAccountOffer.PoolHint(next: ranked(others, at: facts.now).first?.home.id)
        )
    }
}
