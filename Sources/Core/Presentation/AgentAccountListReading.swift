public enum AgentAccountListReading {
    public enum Tone: Sendable, Equatable {
        case ready
        case busy
        case warning
        case quiet
    }

    public struct Reading: Sendable, Equatable {
        public var text: String
        public var tone: Tone

        public init(text: String, tone: Tone) {
            self.text = text
            self.tone = tone
        }
    }

    public static let signedIn = "Signed in"
    public static let unconfirmed = "Not confirmed"

    public static func reading(
        session: String, expires: String?, poolStatus: String?, isMember: Bool, isLimited: Bool
    ) -> Reading {
        if let poolStatus, isMember {
            if isLimited { return Reading(text: poolStatus, tone: .warning) }
            guard session == signedIn || session == unconfirmed else { return Reading(text: session, tone: .warning) }
            return Reading(text: poolStatus, tone: poolStatus.hasPrefix("Active") ? .busy : .ready)
        }
        let tone: Tone = switch session {
        case signedIn: .ready
        case unconfirmed: .quiet
        default: .warning
        }
        guard tone != .warning, let expires, !expires.isEmpty else { return Reading(text: session, tone: tone) }
        return Reading(text: "\(session) \u{00B7} expires \(expires)", tone: tone)
    }

    public static func summary(accounts: Int, inPool: Int?) -> String {
        let counted = accounts == 1 ? "1 account" : "\(accounts) accounts"
        guard let inPool, accounts > 0 else { return accounts == 0 ? "" : counted }
        return "\(counted) \u{00B7} \(inPool) in the pool"
    }

    public static func plan(_ raw: String) -> String {
        raw.capitalizedFirst
    }

    public static func emptyTitle(for provider: AgentKind) -> String {
        "No \(provider.label) account on this Mac yet"
    }
}
