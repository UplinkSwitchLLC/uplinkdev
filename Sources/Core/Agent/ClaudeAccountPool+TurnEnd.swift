import Foundation

extension ClaudeAccountPool {
    public struct TurnEnd: Sendable, Equatable {
        public var cause: TurnStopCause
        public var cliReset: Date?

        public init(cause: TurnStopCause, cliReset: Date? = nil) {
            self.cause = cause
            self.cliReset = cliReset
        }
    }

    static let turnWindow = 200

    public static func turnEnd(of messages: [Message]) -> TurnEnd {
        let cause = TurnStopCause.ofLastTurn(messages: messages, agent: provider)
        guard cause == .usageLimit else { return TurnEnd(cause: cause) }
        return TurnEnd(cause: cause, cliReset: cliReset(in: messages))
    }

    static func cliReset(in messages: [Message]) -> Date? {
        let turn = messages.sorted { $0.seq < $1.seq }.reversed().prefix { !$0.kind.opensTurn }
        return turn.lazy.compactMap { row -> Date? in
            guard row.kind == .assistantText,
                  let seconds = JSONValue.parse(row.payload)?["api_error_params"]?["rate_limit_info"]?["resetsAt"]?
                    .doubleValue
            else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }.first
    }

    public static func readTurnEnd(sessionID: SessionID, in store: Store) async throws -> TurnEnd {
        let newest = try await store.nextSeq(sessionID: sessionID) - 1
        return turnEnd(of: try await store.messages(sessionID: sessionID, afterSeq: newest - turnWindow))
    }

    @discardableResult
    public mutating func settle(
        _ end: TurnEnd, succeeded: Bool, on account: AgentAccountID, quotas: [AgentQuota], at now: Date
    ) -> Bool {
        if end.cause == .usageLimit {
            recordLimit(
                on: account, cliReset: end.cliReset,
                quotaReset: Self.quotaReset(of: account, in: quotas, at: now), at: now
            )
            return true
        }
        guard succeeded else { return forgetExpired(at: now) }
        let cleared = recordSuccess(on: account)
        return forgetExpired(at: now) || cleared
    }

    public static func activeWorkspaces(in store: Store) async throws -> [AgentAccountID: Int] {
        var seen: [AgentAccountID: Set<WorkspaceID>] = [:]
        for activity in try await store.sessionActivity() {
            guard let session = try await store.session(id: activity.sessionID),
                  session.agentKind == provider, let account = session.accountID
            else { continue }
            seen[account, default: []].insert(activity.workspaceID)
        }
        return seen.mapValues(\.count)
    }
}
