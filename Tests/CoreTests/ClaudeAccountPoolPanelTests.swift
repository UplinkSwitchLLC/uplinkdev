import Testing
import Foundation
@testable import Core

@Suite("The Claude account pool in Settings, Agents")
struct ClaudeAccountPoolPanelTests {
    private let now = PoolFixture.now
    private let first = PoolFixture.first
    private let second = PoolFixture.second
    private let third = PoolFixture.third

    private var standings: [AgentAccountStanding] {
        [
            AgentAccountStanding(
                home: AccountFixture.defaultClaude, identity: AgentAccountIdentity(plan: "max"),
                cliReport: .unanswered, isolationDoubt: nil
            ),
            AccountFixture.standing(first, email: "ada@first.example"),
            AccountFixture.standing(second, email: "grace@second.example"),
            AccountFixture.standing(third, exists: false),
            AccountFixture.standing(AccountFixture.defaultCodex),
        ]
    }

    private func panel(
        _ pool: ClaudeAccountPool, activity: [AgentAccountID: Int] = [:], at time: Date? = nil,
        profileDefault: AgentAccountID? = nil
    ) -> ClaudeAccountPoolPanel {
        ClaudeAccountPoolPanel.make(ClaudeAccountPoolPanel.Input(
            pool: pool, holder: .initial, standings: standings, activity: activity,
            profileDefault: profileDefault, now: time ?? now, locale: PoolFixture.gb, timeZone: PoolFixture.utc
        ))
    }

    @Test func everyClaudeAccountThatIsThereIsARow() {
        let rows = panel(PoolFixture.pool([first])).rows

        #expect(rows.map(\.id) == [AccountFixture.defaultClaude.id, first.id, second.id])
        #expect(rows.map(\.title) == ["Default account", "ada@first.example", "grace@second.example"])
        #expect(rows.map(\.plan) == ["Max", nil, nil])
        #expect(rows.map(\.isMember) == [false, true, false])
    }

    @Test func eachMemberSaysWhetherItIsReadyBusyOrLimited() {
        var pool = PoolFixture.pool([AccountFixture.defaultClaude, first, second])
        pool.recordLimit(on: second.id, cliReset: PoolFixture.cliReset, quotaReset: nil, at: now)
        let rows = panel(pool, activity: [first.id: 2, AccountFixture.defaultClaude.id: 1]).rows

        #expect(rows.map(\.status) == [
            "Active in 1 workspace",
            "Active in 2 workspaces",
            "Rate-limited until 19:50, resets in 2h 3m",
        ])
        #expect(rows.map(\.isLimited) == [false, false, true])
    }

    @Test func theCountdownMovesWithTheClock() {
        var pool = PoolFixture.pool([first, second])
        pool.recordLimit(on: second.id, cliReset: PoolFixture.cliReset, quotaReset: nil, at: now)

        let later = panel(pool, at: PoolFixture.cliReset.addingTimeInterval(-90)).rows.last?.status
        let past = panel(pool, at: PoolFixture.cliReset).rows.last?.status

        #expect(later == "Rate-limited until 19:50, resets in 1 min")
        #expect(past == "Ready")
    }

    @Test func theDefaultIsTheProfilesChoiceOrElseThisMacsLogin() {
        #expect(panel(PoolFixture.pool([first])).rows.map(\.isDefault) == [true, false, false])
        #expect(panel(PoolFixture.pool([first]), profileDefault: second.id).rows.map(\.isDefault) == [false, false, true])
    }

    @Test func anAccountOutOfThePoolSaysSo() {
        #expect(panel(PoolFixture.pool([first, second])).rows.first?.status == "Not in the pool")
    }

    @Test func fewerThanTwoMembersAsksForAnother() {
        #expect(panel(PoolFixture.pool([first])).notes == [ClaudeAccountPoolPanel.fewMembers])
        #expect(panel(PoolFixture.pool([first, second])).notes.isEmpty)
    }

    @Test func aProfileDefaultIsNamedAsWinning() {
        let notes = panel(PoolFixture.pool([first, second]), profileDefault: first.id).notes

        #expect(notes == [
            "New chats run ada@first.example, the default this profile chose in Profile Settings, because a chosen "
                + "account always wins. The pool still moves a chat that reaches its limit.",
        ])
    }

    @Test func theSettingsAreThePools() {
        var pool = PoolFixture.pool([first, second])
        pool.autoPick = false
        pool.rotation = .automatic
        let shown = panel(pool)

        #expect(!shown.autoPick)
        #expect(shown.rotation == .automatic)
        #expect(ClaudeAccountPool.Rotation.allCases.map(\.title) == ["Off", "Ask", "Move automatically"])
    }

    @Test func aProfileWithItsOwnAccountsListsItsOwn() {
        let client = ProfileID("client")
        let book = AgentAccountChoiceBook(
            profiles: [client: [.claudeCode: second.id]],
            accounts: ProfileAccounts(owners: [second.id: client], sources: [client: .own])
        )
        var pool = ClaudeAccountPool()
        pool.set(second.id, member: true, of: client)
        let shown = ClaudeAccountPoolPanel.make(
            pool: pool, in: client, book: book, standings: standings, activity: [:], now: now
        )

        #expect(shown.holder == client)
        #expect(shown.rows.map(\.id) == [AccountFixture.defaultClaude.id, second.id])
        #expect(shown.rows.last?.isMember == true)
        #expect(shown.notes.count == 2)
    }

    @Test func theFootnoteSaysWhatThePoolIsAndIsNot() {
        #expect(ClaudeAccountPoolPanel.footnote.contains("its own Claude Code sign-in on this Mac"))
        #expect(ClaudeAccountPoolPanel.footnote.contains("only chooses which one a chat runs under"))
    }
}
