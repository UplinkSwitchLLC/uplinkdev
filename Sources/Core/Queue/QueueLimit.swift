import Foundation

public enum QueueLimit {
    public static let moveGrace: TimeInterval = 300

    public enum Decision: Sendable, Equatable {
        case awaitMove
        case park(until: Date)
        case fail(String)
    }

    public static func rotation(
        _ rotation: ClaudeAccountPool.Rotation, isQueuedTask: Bool, movesOnLimit: Bool
    ) -> ClaudeAccountPool.Rotation {
        guard isQueuedTask, movesOnLimit, rotation == .ask else { return rotation }
        return .automatic
    }

    public static func decide(
        agent: AgentKind, model: String, account: AgentAccountID?, pool: ClaudeAccountPool, movesOnLimit: Bool,
        moveStartedAt: Date?, now: Date
    ) -> Decision {
        guard agent == ClaudeAccountPool.provider else {
            return .fail("\(agent.label) stopped on its usage limit, and the queue moves only Claude Code between accounts.")
        }
        guard !GatewayModelName.isGateway(model) else {
            return .fail("The turn stopped on a usage limit, and a task on a gateway model is never moved to another account.")
        }
        let members = account.flatMap { own in pool.members.first { $0.accounts.contains(own) }?.accounts } ?? []
        let others = members.filter { $0 != account }
        let free = others.filter { pool.cooldown(of: $0, at: now) == nil }
        let movable = movesOnLimit && pool.rotation != .off && !free.isEmpty
        if movable, moveStartedAt.map({ now.timeIntervalSince($0) < moveGrace }) ?? true {
            return .awaitMove
        }
        let resets = ([account].compactMap { $0 } + others).compactMap { pool.cooldown(of: $0, at: now)?.until }
        let own = account.flatMap { pool.cooldown(of: $0, at: now)?.until }
        let until = (movable ? own : resets.min()) ?? own ?? now.addingTimeInterval(ClaudeAccountPool.assumedCooldown)
        return .park(until: until)
    }

    public static func isGatewayBudgetStop(_ summary: String) -> Bool {
        summary.contains("through the gateway today") || summary.contains("across every workspace, and the daily budget")
    }

    public static func budgetSentence(_ summary: String) -> String {
        "The gateway refused the turn because its daily budget is spent: "
            + summary.trimmingCharacters(in: .whitespacesAndNewlines)
            + " The queue stops starting tasks until you raise the budget and resume it."
    }
}
