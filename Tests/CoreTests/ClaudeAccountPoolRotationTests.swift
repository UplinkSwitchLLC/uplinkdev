import Testing
import Foundation
@testable import Core

@Suite("The Claude account pool: moving a chat that hit its limit")
struct ClaudeAccountPoolRotationTests {
    private let now = PoolFixture.now
    private let first = PoolFixture.first
    private let second = PoolFixture.second

    private var standings: [AgentAccountStanding] {
        [
            AccountFixture.standing(AccountFixture.defaultClaude),
            AccountFixture.standing(first, email: "ada@first.example"),
            AccountFixture.standing(second, email: "grace@second.example"),
        ]
    }

    private func chat(model: String = "opus", agent: AgentKind = .claudeCode) -> Session {
        var session = Session(workspaceID: WorkspaceID("w"), model: model)
        session.agentKind = agent
        session.accountID = first.id
        return session
    }

    private func stop(
        _ pool: ClaudeAccountPool,
        cause: TurnStopCause = .usageLimit,
        session: Session? = nil,
        choice: AgentAccountChoice.Reason = .providerDefault,
        members: [AgentAccountHome]? = nil
    ) -> ClaudeAccountPool.Move {
        pool.decideMove(after: ClaudeAccountPool.Stop(
            cause: cause,
            session: session ?? chat(),
            account: first.id,
            choice: choice,
            holder: .initial,
            candidates: (members ?? [first, second]).map {
                ClaudeAccountPool.Candidate(home: $0, usage: nil, activeWorkspaces: 0)
            },
            standings: standings,
            now: now,
            locale: PoolFixture.gb,
            timeZone: PoolFixture.utc
        ))
    }

    private func pool(_ rotation: ClaudeAccountPool.Rotation) -> ClaudeAccountPool {
        var pool = PoolFixture.pool([first, second])
        pool.rotation = rotation
        pool.recordLimit(on: first.id, cliReset: PoolFixture.cliReset, quotaReset: nil, at: now)
        return pool
    }

    @Test func offIsNothing() {
        #expect(stop(pool(.off)) == .nothing)
    }

    @Test func askOffersTheNextAccountByName() {
        #expect(stop(pool(.ask)) == .offer(
            second,
            "The usage limit stopped this chat on ada@first.example. The account pool would continue it on "
                + "grace@second.example: choose Continue on grace@second.example in the menu bar panel to move it."
        ))
    }

    @Test func automaticMovesToTheNextAccount() {
        let move = stop(pool(.automatic))

        #expect(move.target == second)
        #expect(move.sentence == "The usage limit stopped this chat on ada@first.example, so it continues on "
            + "grace@second.example, which is told what the conversation held so far.")
    }

    @Test(arguments: [ClaudeAccountPool.Rotation.ask, .automatic])
    func anyOtherStopIsNothing(_ rotation: ClaudeAccountPool.Rotation) {
        #expect(stop(pool(rotation), cause: .other) == .nothing)
    }

    @Test(arguments: [ClaudeAccountPool.Rotation.ask, .automatic])
    func aGatewayModelIsNeverMoved(_ rotation: ClaudeAccountPool.Rotation) {
        #expect(stop(pool(rotation), session: chat(model: "gateway:opus")) == .nothing)
    }

    @Test(arguments: [ClaudeAccountPool.Rotation.ask, .automatic])
    func aChatOnTheProjectsChosenAccountIsLeftToTheQuotaOffer(_ rotation: ClaudeAccountPool.Rotation) {
        #expect(stop(pool(rotation), choice: .project) == .nothing)
    }

    @Test(arguments: [ClaudeAccountPool.Rotation.ask, .automatic])
    func anotherAgentIsNeverMoved(_ rotation: ClaudeAccountPool.Rotation) {
        #expect(stop(pool(rotation), session: chat(agent: .codex)) == .nothing)
    }

    @Test(arguments: [ClaudeAccountPool.Rotation.ask, .automatic])
    func aChatOffThePoolIsNotMoved(_ rotation: ClaudeAccountPool.Rotation) {
        #expect(stop(pool(rotation), members: [second, PoolFixture.third]) == .nothing)
    }

    @Test(arguments: [ClaudeAccountPool.Rotation.ask, .automatic])
    func aPoolOfOneMovesNothing(_ rotation: ClaudeAccountPool.Rotation) {
        #expect(stop(pool(rotation), members: [first]) == .nothing)
    }

    @Test(arguments: [ClaudeAccountPool.Rotation.ask, .automatic])
    func aProfileDefaultCanBeMovedFrom(_ rotation: ClaudeAccountPool.Rotation) {
        #expect(stop(pool(rotation), choice: .profile).sentence != nil)
    }

    @Test(arguments: [ClaudeAccountPool.Rotation.ask, .automatic])
    func everyMemberLimitedSaysWhenTheFirstResets(_ rotation: ClaudeAccountPool.Rotation) {
        var limited = pool(rotation)
        limited.recordLimit(on: second.id, cliReset: nil, quotaReset: nil, at: now)

        #expect(stop(limited) == .everyMemberLimited(
            "Every account in the Claude Code pool has reached its usage limit, so this chat stays where it is. "
                + "The first to reset is grace@second.example, at 18:46 (in 1h)."
        ))
    }

    @Test func theClockNamesTheDayWhenItIsNotToday() {
        let tomorrow = now.addingTimeInterval(86_400)
        let said = ClaudeAccountPool.clock(tomorrow, from: now, locale: PoolFixture.gb, timeZone: PoolFixture.utc)

        #expect(said.contains("26"))
        #expect(said.contains("17:46"))
    }

    @Test func theQuotaOfferNamesThePoolsPickFirstAndMovesOnlyThisChat() {
        let session = chat()
        let offer = QuotaAccountOffer.make(QuotaAccountOffer.Input(
            session: session,
            current: first,
            standings: standings,
            notices: [MenuBarPanelContent.LimitNotice(provider: .claudeCode, title: "Usage limit", resetsAt: PoolFixture.cliReset)],
            signedOut: nil,
            isTurnInFlight: false,
            lastTurnEndedCleanly: false,
            projectName: "web",
            now: now,
            pool: QuotaAccountOffer.PoolHint(next: second.id)
        ))

        #expect(offer?.choices.first?.home == second)
        #expect(offer?.choices.first?.button == "Continue on grace@second.example")
        #expect(offer?.notes.first == "The account pool would pick grace@second.example.")
        #expect(offer?.notes.contains { $0.contains("Only this chat moves") } == true)
        #expect(offer?.notes.contains { $0.contains("project moves to that account") } == false)
    }

    @Test func theOfferSeatIsTheAccountTheChatRunsUnderWithItsCooldown() {
        let seat = pool(.ask).offerSeat(ClaudeAccountPool.OfferFacts(
            session: chat(),
            base: AccountFixture.defaultClaude,
            holder: .initial,
            projectChose: false,
            standings: standings,
            quotas: [],
            shown: [],
            activity: [:],
            now: now
        ))

        #expect(seat.current == first)
        #expect(seat.notices == [MenuBarPanelContent.LimitNotice(
            provider: .claudeCode, title: ClaudeAccountPool.limitTitle, resetsAt: PoolFixture.cliReset
        )])
        #expect(seat.hint == QuotaAccountOffer.PoolHint(next: second.id))
        #expect(seat.keepsProjectChoice)
    }

    @Test func aProjectChoiceKeepsTheOfferAsItWas() {
        let shown = [MenuBarPanelContent.LimitNotice(provider: .claudeCode, title: "5 hours", resetsAt: nil)]
        let seat = pool(.ask).offerSeat(ClaudeAccountPool.OfferFacts(
            session: chat(), base: AccountFixture.defaultClaude, holder: .initial, projectChose: true,
            standings: standings, quotas: [], shown: shown, activity: [:], now: now
        ))

        #expect(seat == ClaudeAccountPool.OfferSeat(current: AccountFixture.defaultClaude, notices: shown, hint: nil))
    }

    @Test func aPooledRestartDoesNotChooseForTheProject() throws {
        let input = { (keeps: Bool) in
            AgentTurnRestart.Input(
                isWorkspaceArchiving: false, session: chat(), resolution: .resolved(first), target: second,
                isTurnInFlight: false, switchRefusal: nil, usesInteractiveTerminal: false, keepsProjectChoice: keeps
            )
        }

        #expect(try AgentTurnRestart.decide(input(true)).get().steps == [.switchAgent])
        #expect(try AgentTurnRestart.decide(input(false)).get().steps == [.chooseAccount, .switchAgent])
    }
}
