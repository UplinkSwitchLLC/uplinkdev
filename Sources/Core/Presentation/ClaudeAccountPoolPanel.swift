import Foundation

public struct ClaudeAccountPoolPanel: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public let id: AgentAccountID
        public let title: String
        public let plan: String?
        public let status: String
        public let isMember: Bool
        public let isLimited: Bool
        public let isDefault: Bool
    }

    public static let title = "Account pool"
    public static let addTitle = "Add Claude account…"
    public static let autoPickTitle = "Auto-pick the least-used account for new workspaces"
    public static let rotationTitle = "When an account hits its limit"
    public static let footnote =
        "Each account in the pool is its own Claude Code sign-in on this Mac, made with claude auth login. "
            + "UplinkDev only chooses which one a chat runs under: it never moves a sign-in between accounts "
            + "and never talks to Anthropic itself."
    public static let fewMembers = "Tick two accounts or more for the pool to choose between them."

    public let holder: ProfileID
    public let rows: [Row]
    public let autoPick: Bool
    public let rotation: ClaudeAccountPool.Rotation
    public let notes: [String]

    public struct Input: Sendable {
        public var pool: ClaudeAccountPool
        public var holder: ProfileID
        public var standings: [AgentAccountStanding]
        public var activity: [AgentAccountID: Int]
        public var profileDefault: AgentAccountID?
        public var now: Date
        public var locale: Locale
        public var timeZone: TimeZone

        public init(
            pool: ClaudeAccountPool,
            holder: ProfileID,
            standings: [AgentAccountStanding],
            activity: [AgentAccountID: Int],
            profileDefault: AgentAccountID? = nil,
            now: Date,
            locale: Locale = .current,
            timeZone: TimeZone = .current
        ) {
            self.pool = pool
            self.holder = holder
            self.standings = standings
            self.activity = activity
            self.profileDefault = profileDefault
            self.now = now
            self.locale = locale
            self.timeZone = timeZone
        }
    }

    public static func make(
        pool: ClaudeAccountPool,
        in profile: ProfileID,
        book: AgentAccountChoiceBook,
        standings: [AgentAccountStanding],
        activity: [AgentAccountID: Int],
        now: Date
    ) -> ClaudeAccountPoolPanel {
        let holder = ClaudeAccountPool.holder(of: profile, accounts: book.accounts)
        return make(Input(
            pool: pool,
            holder: holder,
            standings: book.accounts.reachable(standings, from: profile),
            activity: activity,
            profileDefault: book.profiles[holder]?[ClaudeAccountPool.provider],
            now: now
        ))
    }

    public static func make(_ input: Input) -> ClaudeAccountPoolPanel {
        let provider = ClaudeAccountPool.provider
        let present = Set(AgentAccountChoice.present(in: input.standings).map(\.id))
        let mine = input.standings.filter { $0.home.provider == provider && present.contains($0.home.id) }
        let rows = mine.map { standing in
            let id = standing.home.id
            let isMember = input.pool.isMember(id, of: input.holder)
            let cooldown = input.pool.cooldown(of: id, at: input.now)
            return Row(
                id: id,
                title: AgentAccountNames.title(of: standing, among: input.standings),
                plan: standing.identity.plan.map(\.capitalizedFirst),
                status: status(
                    isMember: isMember, cooldown: cooldown, active: input.activity[id] ?? 0, input: input
                ),
                isMember: isMember,
                isLimited: cooldown != nil,
                isDefault: input.profileDefault.map { $0 == id } ?? standing.home.isDefault
            )
        }
        return ClaudeAccountPoolPanel(
            holder: input.holder,
            rows: rows,
            autoPick: input.pool.autoPick,
            rotation: input.pool.rotation,
            notes: notes(rows: rows, input: input)
        )
    }

    static func status(
        isMember: Bool, cooldown: ClaudeAccountPool.Cooldown?, active: Int, input: Input
    ) -> String {
        guard isMember else { return "Not in the pool" }
        if let cooldown {
            let time = ClaudeAccountPool.clock(cooldown.until, from: input.now, locale: input.locale, timeZone: input.timeZone)
            return "Rate-limited until \(time), resets \(QuotaCountdown.phrase(until: cooldown.until, from: input.now))"
        }
        guard active > 0 else { return "Ready" }
        return active == 1 ? "Active in 1 workspace" : "Active in \(active) workspaces"
    }

    static func notes(rows: [Row], input: Input) -> [String] {
        var notes: [String] = []
        if rows.filter(\.isMember).count < 2 { notes.append(fewMembers) }
        if input.pool.autoPick, let chosen = input.profileDefault,
           let standing = input.standings.first(where: { $0.home.id == chosen }) {
            let name = AgentAccountNames.reference(to: standing, among: input.standings)
            notes.append(
                "New chats run \(name), the default this profile chose in Profile Settings, because a chosen "
                    + "account always wins. The pool still moves a chat that reaches its limit."
            )
        }
        return notes
    }
}
