import Foundation

extension ClaudeAccountPool {
    public enum Move: Sendable, Equatable {
        case nothing
        case offer(AgentAccountHome, String)
        case move(AgentAccountHome, String)
        case everyMemberLimited(String)

        public var sentence: String? {
            switch self {
            case .nothing: nil
            case .offer(_, let sentence), .move(_, let sentence), .everyMemberLimited(let sentence): sentence
            }
        }

        public var target: AgentAccountHome? {
            guard case .move(let home, _) = self else { return nil }
            return home
        }
    }

    public struct Stop: Sendable {
        public var cause: TurnStopCause
        public var session: Session
        public var account: AgentAccountID?
        public var choice: AgentAccountChoice.Reason
        public var holder: ProfileID
        public var candidates: [Candidate]
        public var standings: [AgentAccountStanding]
        public var now: Date
        public var locale: Locale
        public var timeZone: TimeZone

        public init(
            cause: TurnStopCause,
            session: Session,
            account: AgentAccountID?,
            choice: AgentAccountChoice.Reason,
            holder: ProfileID,
            candidates: [Candidate],
            standings: [AgentAccountStanding],
            now: Date,
            locale: Locale = .current,
            timeZone: TimeZone = .current
        ) {
            self.cause = cause
            self.session = session
            self.account = account
            self.choice = choice
            self.holder = holder
            self.candidates = candidates
            self.standings = standings
            self.now = now
            self.locale = locale
            self.timeZone = timeZone
        }
    }

    public func decideMove(after stop: Stop) -> Move {
        guard rotation != .off, stop.cause == .usageLimit, stop.session.agentKind == Self.provider,
              !GatewayModelName.isGateway(stop.session.model), stop.choice != .project,
              let account = stop.account, let current = stop.candidates.first(where: { $0.home.id == account })
        else { return .nothing }
        let others = stop.candidates.filter { $0.home.id != account }
        guard !others.isEmpty else { return .nothing }
        let name = { (home: AgentAccountHome) in AgentAccountNames.spoken(of: home, among: stop.standings) }
        guard let next = ranked(others, at: stop.now).first?.home else {
            return .everyMemberLimited(everyMemberLimited(stop.candidates, stop: stop))
        }
        switch rotation {
        case .off:
            return .nothing
        case .ask:
            return .offer(next, Self.offerSentence(from: name(current.home), to: name(next)))
        case .automatic:
            return .move(next, Self.moveSentence(from: name(current.home), to: name(next)))
        }
    }

    public static func offerSentence(from current: String, to next: String) -> String {
        "The usage limit stopped this chat on \(current). The account pool would continue it on \(next): "
            + "choose Continue on \(next) in the menu bar panel to move it."
    }

    public static func moveSentence(from current: String, to next: String) -> String {
        "The usage limit stopped this chat on \(current), so it continues on \(next), "
            + "which is told what the conversation held so far."
    }

    func everyMemberLimited(_ candidates: [Candidate], stop: Stop) -> String {
        let earliest = candidates.compactMap { candidate in
            cooldown(of: candidate.home.id, at: stop.now).map { (candidate.home, $0.until) }
        }
        .min { $0.1 < $1.1 }
        guard let earliest else { return Self.everyMemberLimitedWithoutTime }
        return Self.everyMemberLimitedSentence(
            first: AgentAccountNames.spoken(of: earliest.0, among: stop.standings),
            at: Self.clock(earliest.1, from: stop.now, locale: stop.locale, timeZone: stop.timeZone),
            in: QuotaCountdown.phrase(until: earliest.1, from: stop.now)
        )
    }

    public static let everyMemberLimitedWithoutTime =
        "Every account in the Claude Code pool has reached its usage limit, so this chat stays where it is."

    public static func everyMemberLimitedSentence(first: String, at time: String, in phrase: String) -> String {
        "Every account in the Claude Code pool has reached its usage limit, so this chat stays where it is. "
            + "The first to reset is \(first), at \(time) (\(phrase))."
    }

    public static func clock(_ date: Date, from now: Date, locale: Locale, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone)
        guard !calendar.isDate(date, inSameDayAs: now) else { return date.formatted(time) }
        let day = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone)
        return date.formatted(day)
    }
}
