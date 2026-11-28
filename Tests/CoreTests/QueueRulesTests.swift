import Foundation
import Testing
@testable import Core

@Suite("queue rules")
struct QueueRulesTests {
    static let now = Date(timeIntervalSince1970: 1_795_000_000)

    static func pool(_ accounts: [String], limited: [String: TimeInterval], rotation: ClaudeAccountPool.Rotation = .ask) -> ClaudeAccountPool {
        var pool = ClaudeAccountPool(rotation: rotation)
        for account in accounts { pool.set(AgentAccountID(account), member: true, of: ProfileID.initial) }
        for (account, seconds) in limited {
            pool.recordLimit(on: AgentAccountID(account), cliReset: now.addingTimeInterval(seconds), quotaReset: nil, at: now)
        }
        return pool
    }

    static func decide(_ pool: ClaudeAccountPool, agent: AgentKind = .claudeCode, model: String = "opus", moves: Bool = true, since: Date? = nil) -> QueueLimit.Decision {
        QueueLimit.decide(
            agent: agent, model: model, account: AgentAccountID("one"), pool: pool, movesOnLimit: moves,
            moveStartedAt: since, now: now
        )
    }

    @Test("Ask becomes a move for a queued task with the setting on, and nothing else changes")
    func rotation() {
        #expect(QueueLimit.rotation(.ask, isQueuedTask: true, movesOnLimit: true) == .automatic)
        #expect(QueueLimit.rotation(.ask, isQueuedTask: false, movesOnLimit: true) == .ask)
        #expect(QueueLimit.rotation(.ask, isQueuedTask: true, movesOnLimit: false) == .ask)
        #expect(QueueLimit.rotation(.off, isQueuedTask: true, movesOnLimit: true) == .off)
        #expect(QueueLimit.rotation(.automatic, isQueuedTask: false, movesOnLimit: false) == .automatic)
    }

    @Test("a healthy member means the move is awaited; every member limited parks until the earliest reset")
    func limits() {
        let healthy = Self.pool(["one", "two"], limited: ["one": 3_600])
        #expect(Self.decide(healthy) == .awaitMove)
        #expect(Self.decide(healthy, since: Self.now.addingTimeInterval(-QueueLimit.moveGrace)) == .park(until: Self.now.addingTimeInterval(3_600)))
        #expect(Self.decide(healthy, moves: false) == .park(until: Self.now.addingTimeInterval(3_600)))
        let off = Self.pool(["one", "two"], limited: ["one": 3_600], rotation: .off)
        #expect(Self.decide(off) == .park(until: Self.now.addingTimeInterval(3_600)))
        let all = Self.pool(["one", "two"], limited: ["one": 3_600, "two": 900])
        #expect(Self.decide(all) == .park(until: Self.now.addingTimeInterval(900)))
        let alone = Self.pool([], limited: [:])
        #expect(Self.decide(alone) == .park(until: Self.now.addingTimeInterval(ClaudeAccountPool.assumedCooldown)))
    }

    @Test("a gateway model and another harness are never moved")
    func neverMoved() {
        let healthy = Self.pool(["one", "two"], limited: ["one": 3_600])
        guard case .fail = Self.decide(healthy, model: "gateway:big") else { Issue.record("a gateway model was moved"); return }
        guard case .fail = Self.decide(healthy, agent: .codex) else { Issue.record("Codex was moved"); return }
    }

    @Test("the gateway's budget refusal is recognised from its sentence")
    func budget() {
        let workspace = GatewayBudgetVerdict.workspaceExhausted(spent: 5, limit: 5).sentence
        let global = GatewayBudgetVerdict.globalExhausted(spent: 5, limit: 5).sentence
        #expect(QueueLimit.isGatewayBudgetStop(workspace))
        #expect(QueueLimit.isGatewayBudgetStop(global))
        #expect(!QueueLimit.isGatewayBudgetStop("The tests failed."))
    }

    @Test("restart recovery in every state")
    func recovery() {
        let ws = WorkspaceID("w")
        typealias Facts = QueueRecovery.Facts
        let gone = Facts(workspaceExists: false, chatExists: false)
        let idle = Facts(workspaceExists: true, chatExists: true)
        let mid = Facts(workspaceExists: true, chatExists: true, midTurn: true)
        let queued = Facts(workspaceExists: true, chatExists: true, messageWaiting: true)
        let ended = Facts(workspaceExists: true, chatExists: true, endedAfterMarker: true)
        #expect(QueueRecovery.decide(.running(ws), facts: gone) == .fail(QueueRecovery.workspaceGone))
        #expect(QueueRecovery.decide(.running(ws), facts: idle) == .resend)
        #expect(QueueRecovery.decide(.running(ws), facts: mid) == .carryOn)
        #expect(QueueRecovery.decide(.running(ws), facts: queued) == .carryOn)
        #expect(QueueRecovery.decide(.running(ws), facts: ended) == .carryOn)
        #expect(QueueRecovery.decide(.verifying(attempt: 1), facts: idle) == .verifyAgain)
        #expect(QueueRecovery.decide(.verifying(attempt: 1), facts: gone) == .fail(QueueRecovery.workspaceGone))
        #expect(QueueRecovery.decide(.reviewing(round: 1), facts: idle) == .carryOn)
        #expect(QueueRecovery.decide(.reviewing(round: 1), facts: gone) == .fail(QueueRecovery.workspaceGone))
        #expect(QueueRecovery.decide(.queued, facts: gone) == .carryOn)
        #expect(QueueRecovery.decide(.succeeded, facts: gone) == .carryOn)
    }

    @Test("the queue working is one more reason the sleep rule counts")
    func sleep() {
        #expect(SleepPrevention.reasons(runningAgents: 0, queueIsWorking: false) == 0)
        #expect(SleepPrevention.reasons(runningAgents: 0, queueIsWorking: true) == 1)
        #expect(SleepPrevention.reasons(runningAgents: 2, queueIsWorking: true) == 3)
        #expect(SleepPrevention.preventsSleep(isEnabled: true, runningCount: SleepPrevention.reasons(runningAgents: 0, queueIsWorking: true)))
        #expect(!SleepPrevention.preventsSleep(isEnabled: false, runningCount: SleepPrevention.reasons(runningAgents: 0, queueIsWorking: true)))
        #expect(!SleepPrevention.preventsSleep(isEnabled: true, runningCount: SleepPrevention.reasons(runningAgents: 0, queueIsWorking: false)))
    }

    @Test("workspace_run from a chat: every agent kind against every permission mode")
    func consent() {
        let asks: Set<AgentKind> = [.claudeCode, .antigravity, .native]
        for agent in AgentKind.allCases {
            #expect(agent.asksBeforeBridgeTools == asks.contains(agent), "\(agent)")
            #expect(WorkspaceRunConsent.decide(agent: agent, authority: .ownersClient) == .runs)
            #expect(WorkspaceRunConsent.decide(agent: agent, authority: .unaskedOrchestrator) == .runs)
            for mode in PermissionMode.allCases {
                let verdict = WorkspaceRunConsent.decide(agent: agent, authority: .chat(mode))
                if mode == .bypassPermissions {
                    #expect(verdict == .runs, "\(agent) \(mode)")
                } else if asks.contains(agent) {
                    #expect(verdict == .asksTheOwner, "\(agent) \(mode)")
                } else {
                    #expect(verdict == .refused(WorkspaceRunConsent.refusal(agent)), "\(agent) \(mode)")
                }
            }
        }
    }
}
