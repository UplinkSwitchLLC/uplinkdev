import Testing
import Foundation
@testable import Core

@Suite("The Claude account pool: which account a new chat runs under")
struct ClaudeAccountPoolSelectionTests {
    private let now = PoolFixture.now
    private let first = PoolFixture.first
    private let second = PoolFixture.second
    private let third = PoolFixture.third

    private func candidate(_ home: AgentAccountHome, usage: Double? = nil, active: Int = 0) -> ClaudeAccountPool.Candidate {
        ClaudeAccountPool.Candidate(home: home, usage: usage, activeWorkspaces: active)
    }

    private var standings: [AgentAccountStanding] {
        [AccountFixture.defaultClaude, first, second, third].map { AccountFixture.standing($0) }
    }

    private func newChat(model: String = "opus") -> Session {
        Session(workspaceID: WorkspaceID("w"), model: model)
    }

    private var macDefault: AgentAccountChoice {
        AgentAccountChoice(home: AccountFixture.defaultClaude, reason: .providerDefault)
    }

    private func runs(_ choice: AgentAccountChoice) -> AgentAccountLaunch { .runs(choice.home) }

    @Test func theLowestUsageComesFirst() {
        var pool = PoolFixture.pool([first, second])
        let picked = pool.pick(from: [candidate(first, usage: 0.7), candidate(second, usage: 0.2)], at: now)

        #expect(picked == second)
    }

    @Test func withEqualUsageTheFewestActiveWorkspacesWin() {
        var pool = PoolFixture.pool([first, second])
        let picked = pool.pick(
            from: [candidate(first, usage: 0.3, active: 2), candidate(second, usage: 0.3, active: 1)], at: now
        )

        #expect(picked == second)
    }

    @Test func withEverythingEqualTheLeastRecentlyPickedWins() {
        var pool = PoolFixture.pool([first, second])
        pool.notePick(second.id)
        pool.notePick(first.id)
        let picked = pool.pick(from: [candidate(first), candidate(second)], at: now)

        #expect(picked == second)
    }

    @Test func anAccountNeverPickedComesBeforeOneThatWas() {
        var pool = PoolFixture.pool([first, second])
        pool.notePick(first.id)
        let picked = pool.pick(from: [candidate(first), candidate(second)], at: now)

        #expect(picked == second)
    }

    @Test func usageOutranksActivity() {
        var pool = PoolFixture.pool([first, second])
        let picked = pool.pick(
            from: [candidate(first, usage: 0.1, active: 5), candidate(second, usage: 0.5, active: 0)], at: now
        )

        #expect(picked == first)
    }

    @Test func anAccountWithNoReadingCountsAsUnused() {
        var pool = PoolFixture.pool([first, second])
        let picked = pool.pick(from: [candidate(first, usage: 0.1), candidate(second)], at: now)

        #expect(picked == second)
    }

    @Test func anAccountInCooldownIsNeverPicked() {
        var pool = PoolFixture.pool([first, second])
        pool.recordLimit(on: second.id, cliReset: nil, quotaReset: nil, at: now)
        let picked = pool.pick(from: [candidate(first, usage: 0.9), candidate(second, usage: 0)], at: now)

        #expect(picked == first)
    }

    @Test func everyMemberInCooldownPicksNothing() {
        var pool = PoolFixture.pool([first, second])
        pool.recordLimit(on: first.id, cliReset: nil, quotaReset: nil, at: now)
        pool.recordLimit(on: second.id, cliReset: nil, quotaReset: nil, at: now)

        #expect(pool.ranked([candidate(first), candidate(second)], at: now).isEmpty)
    }

    @Test func picksInTheSameSecondGoRoundTheMembers() {
        var pool = PoolFixture.pool([first, second, third])
        let candidates = [candidate(first), candidate(second), candidate(third)]
        let picks = (0..<4).compactMap { _ in pool.pick(from: candidates, at: now)?.id }

        #expect(picks == [first.id, second.id, third.id, first.id])
    }

    @Test func aChatAlreadyPickedForKeepsItsPick() {
        var pool = PoolFixture.pool([first, second])
        let candidates = [candidate(first), candidate(second)]
        let once = pool.pick(from: candidates, at: now)
        let again = pool.pick(from: candidates, earlier: once?.id, at: now)

        #expect(once == again)
        #expect(pool.picks == [first.id])
    }

    @Test func theUsageIsTheFullestWindowOfThatAccount() {
        let quotas = [
            PoolFixture.quota(first.id, 0.2),
            PoolFixture.quota(first.id, 0.6, window: "seven_day"),
            PoolFixture.quota(second.id, 0.9),
            PoolFixture.quota(first.id, 0.99, resets: now.addingTimeInterval(-1), window: "opus"),
        ]

        #expect(ClaudeAccountPool.usage(of: first.id, in: quotas, at: now) == 0.6)
    }

    @Test func aNewChatWithNothingChosenPicksAmongTheMembers() {
        let pool = PoolFixture.pool([first, second])
        let placement = pool.placement(
            session: newChat(), choice: macDefault, launch: runs(macDefault), holder: .initial, standings: standings
        )

        #expect(placement == .picks([first, second]))
    }

    @Test func aProjectChoiceAlwaysWins() {
        let pool = PoolFixture.pool([first, second])
        let chosen = AgentAccountChoice(home: third, reason: .project)

        #expect(pool.placement(
            session: newChat(), choice: chosen, launch: runs(chosen), holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test func aProfileChoiceWinsForANewChat() {
        let pool = PoolFixture.pool([first, second])
        let chosen = AgentAccountChoice(home: third, reason: .profile)

        #expect(pool.placement(
            session: newChat(), choice: chosen, launch: runs(chosen), holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test func aPoolOfOneIsNoPool() {
        let pool = PoolFixture.pool([first])

        #expect(pool.placement(
            session: newChat(), choice: macDefault, launch: runs(macDefault), holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test func autoPickOffLeavesTheDefault() {
        var pool = PoolFixture.pool([first, second])
        pool.autoPick = false

        #expect(pool.placement(
            session: newChat(), choice: macDefault, launch: runs(macDefault), holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test func aGatewayChatIsNotPicked() {
        let pool = PoolFixture.pool([first, second])

        #expect(pool.placement(
            session: newChat(model: "gateway:fast"), choice: macDefault, launch: runs(macDefault),
            holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test func aChatWithHistoryIsNotMovedByAPick() {
        let pool = PoolFixture.pool([first, second])
        var session = newChat()
        session.agentSessionID = "native-1"

        #expect(pool.placement(
            session: session, choice: macDefault, launch: runs(macDefault), holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test func aChatRecordedOnAMemberStaysThere() {
        let pool = PoolFixture.pool([first, second])
        var session = newChat()
        session.accountID = second.id
        session.agentSessionID = "native-1"

        #expect(pool.placement(
            session: session, choice: macDefault, launch: runs(macDefault), holder: .initial, standings: standings
        ) == .keeps(second))
    }

    @Test func aChatRecordedOnAnAccountThatLeftThePoolGoesBackToTheDefault() {
        let pool = PoolFixture.pool([first, second])
        var session = newChat()
        session.accountID = third.id

        #expect(pool.placement(
            session: session, choice: macDefault, launch: runs(macDefault), holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test func membersOfAnotherProfileAreNotPicked() {
        let pool = PoolFixture.pool([first, second], in: ProfileID("client"))

        #expect(pool.placement(
            session: newChat(), choice: macDefault, launch: runs(macDefault), holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test func aProfileThatRefusesWithoutItsOwnAccountStillRefuses() throws {
        let pool = PoolFixture.pool([first, second], in: ProfileID("client"))
        let unchosen = AgentAccountChoice(home: nil, reason: .noAccount)
        let launch = AgentAccountLaunch.decide(choice: unchosen, provider: .claudeCode, outsideUnified: true)
        let resolution = AgentAccountResolution(
            standings: standings, choices: [.claudeCode: unchosen], runsOutsideProfile: true,
            holder: ProfileID("client")
        )

        #expect(pool.placement(
            session: newChat(), choice: unchosen, launch: launch, holder: ProfileID("client"), standings: standings
        ) == .resolved)
        #expect(throws: AgentAccountRefusal.self) { try resolution.launchHome(for: .claudeCode) }
    }

    @Test func anotherAgentIsNeverPooled() {
        let pool = PoolFixture.pool([first, second])
        var session = newChat()
        session.agentKind = .codex
        let codex = AgentAccountChoice(home: AccountFixture.defaultCodex, reason: .providerDefault)

        #expect(pool.placement(
            session: session, choice: codex, launch: runs(codex), holder: .initial, standings: standings
        ) == .resolved)
    }

    @Test("a pick made a moment ago counts as a workspace on that account, so two chats made together spread out")
    func picksInFlightCount() {
        let first = AgentAccountID("one")
        let second = AgentAccountID("two")
        let counted = ClaudeAccountPool.counting(
            [SessionID("a"): first, SessionID("b"): first, SessionID("me"): second],
            besides: SessionID("me"), into: [second: 1]
        )
        #expect(counted == [first: 2, second: 1])
        #expect(ClaudeAccountPool.counting([:], besides: SessionID("me"), into: [first: 3]) == [first: 3])
    }
}
