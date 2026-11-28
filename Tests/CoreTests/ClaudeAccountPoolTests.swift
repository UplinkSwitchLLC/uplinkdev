import Testing
import Foundation
@testable import Core

enum PoolFixture {
    static let now = Date(timeIntervalSince1970: 1_787_680_000)
    static let cliReset = Date(timeIntervalSince1970: 1_787_687_400)
    static let gb = Locale(identifier: "en_GB")
    static let utc = TimeZone(identifier: "UTC") ?? .gmt

    static var first: AgentAccountHome { AccountFixture.extra("first") }
    static var second: AgentAccountHome { AccountFixture.extra("second") }
    static var third: AgentAccountHome { AccountFixture.extra("third") }

    static func pool(_ homes: [AgentAccountHome], in holder: ProfileID = .initial) -> ClaudeAccountPool {
        var pool = ClaudeAccountPool()
        for home in homes { pool.set(home.id, member: true, of: holder) }
        return pool
    }

    static func quota(_ account: AgentAccountID, _ fraction: Double?, resets: Date? = nil, window: String = "five_hour") -> AgentQuota {
        AgentQuota(
            provider: .claudeCode, window: .named(window),
            measure: fraction.map { .fraction($0) } ?? .unknown,
            resetsAt: resets, observedAt: now, account: account
        )
    }
}

@Suite("The Claude account pool: membership, cooldowns and what is saved")
struct ClaudeAccountPoolTests {
    private let first = PoolFixture.first.id
    private let second = PoolFixture.second.id
    private let now = PoolFixture.now

    @Test func membershipIsKeptPerProfileThatHoldsAccounts() {
        var pool = ClaudeAccountPool()
        pool.set(first, member: true, of: .initial)
        pool.set(second, member: true, of: ProfileID("client"))

        #expect(pool.members(of: .initial) == [first])
        #expect(pool.members(of: ProfileID("client")) == [second])
        #expect(!pool.isMember(second, of: .initial))
    }

    @Test func untickingTheLastMemberLeavesNoEmptyEntry() {
        var pool = PoolFixture.pool([PoolFixture.first])
        pool.set(first, member: false, of: .initial)

        #expect(pool.members.isEmpty)
    }

    @Test func tickingTwiceKeepsOneEntry() {
        var pool = PoolFixture.pool([PoolFixture.first])
        pool.set(first, member: true, of: .initial)

        #expect(pool.members(of: .initial) == [first])
    }

    @Test func theResetTheCliNamedIsTheCooldown() {
        var pool = ClaudeAccountPool()
        let cooldown = pool.recordLimit(
            on: first, cliReset: PoolFixture.cliReset, quotaReset: now.addingTimeInterval(60), at: now
        )

        #expect(cooldown.until == PoolFixture.cliReset)
        #expect(cooldown.source == .cli)
    }

    @Test func withoutTheCliTheQuotaReadingsResetIsTheCooldown() {
        var pool = ClaudeAccountPool()
        let reset = now.addingTimeInterval(900)
        let cooldown = pool.recordLimit(on: first, cliReset: nil, quotaReset: reset, at: now)

        #expect(cooldown.until == reset)
        #expect(cooldown.source == .quota)
    }

    @Test func withNeitherTheCooldownIsAnHour() {
        var pool = ClaudeAccountPool()
        let cooldown = pool.recordLimit(on: first, cliReset: nil, quotaReset: nil, at: now)

        #expect(cooldown.until == now.addingTimeInterval(3600))
        #expect(cooldown.source == .assumed)
    }

    @Test func aResetAlreadyPastIsNotBelieved() {
        var pool = ClaudeAccountPool()
        let cooldown = pool.recordLimit(
            on: first, cliReset: now.addingTimeInterval(-10), quotaReset: now.addingTimeInterval(-5), at: now
        )

        #expect(cooldown.source == .assumed)
    }

    @Test func theQuotaResetPrefersASpentWindow() {
        let spent = now.addingTimeInterval(86_400)
        let quotas = [
            PoolFixture.quota(first, 0.4, resets: now.addingTimeInterval(600)),
            PoolFixture.quota(first, 1, resets: spent, window: "seven_day"),
            PoolFixture.quota(second, 1, resets: now.addingTimeInterval(60)),
        ]

        #expect(ClaudeAccountPool.quotaReset(of: first, in: quotas, at: now) == spent)
    }

    @Test func theQuotaResetWithNothingSpentIsTheNearest() {
        let quotas = [
            PoolFixture.quota(first, nil, resets: now.addingTimeInterval(600)),
            PoolFixture.quota(first, nil, resets: now.addingTimeInterval(86_400), window: "seven_day"),
        ]

        #expect(ClaudeAccountPool.quotaReset(of: first, in: quotas, at: now) == now.addingTimeInterval(600))
    }

    @Test func aCooldownEndsWhenItsTimePasses() {
        var pool = ClaudeAccountPool()
        pool.recordLimit(on: first, cliReset: nil, quotaReset: nil, at: now)

        #expect(pool.cooldown(of: first, at: now.addingTimeInterval(3599)) != nil)
        #expect(pool.cooldown(of: first, at: now.addingTimeInterval(3600)) == nil)
        let forgot = pool.forgetExpired(at: now.addingTimeInterval(3600))
        #expect(forgot)
        #expect(pool.cooldowns.isEmpty)
    }

    @Test func aTurnThatSucceedsOnTheAccountEndsItsCooldown() {
        var pool = ClaudeAccountPool()
        pool.recordLimit(on: first, cliReset: nil, quotaReset: nil, at: now)
        let changed = pool.settle(
            ClaudeAccountPool.TurnEnd(cause: .other), succeeded: true, on: first, quotas: [], at: now
        )

        #expect(changed)
        #expect(pool.cooldown(of: first, at: now) == nil)
    }

    @Test func aTurnThatFailedOtherwiseLeavesTheCooldown() {
        var pool = ClaudeAccountPool()
        pool.recordLimit(on: first, cliReset: nil, quotaReset: nil, at: now)
        pool.settle(ClaudeAccountPool.TurnEnd(cause: .other), succeeded: false, on: first, quotas: [], at: now)

        #expect(pool.cooldown(of: first, at: now) != nil)
    }

    @Test func aLimitStopRecordsTheCooldownFromTheTurn() {
        var pool = ClaudeAccountPool()
        pool.settle(
            ClaudeAccountPool.TurnEnd(cause: .usageLimit, cliReset: PoolFixture.cliReset),
            succeeded: true, on: first, quotas: [], at: now
        )

        #expect(pool.cooldown(of: first, at: now)?.until == PoolFixture.cliReset)
    }

    @Test func theResetIsReadFromTheLimitLineTheCliWrote() throws {
        let lines = try fixtureLines("claude-usage-limit.ndjson")
        let chat = SessionID("pool-turn-end")
        let owner = Message(sessionID: chat, seq: 1, kind: .user, payload: Data(#"{"type":"user","message":{"role":"user","content":"go"}}"#.utf8))
        let typed = Message(sessionID: chat, seq: 2, kind: .assistantText, payload: Data(lines[1].utf8))
        let untyped = Message(sessionID: chat, seq: 2, kind: .assistantText, payload: Data(lines[0].utf8))

        #expect(ClaudeAccountPool.turnEnd(of: [owner, typed]) == ClaudeAccountPool.TurnEnd(
            cause: .usageLimit, cliReset: PoolFixture.cliReset
        ))
        #expect(ClaudeAccountPool.turnEnd(of: [owner, untyped]) == ClaudeAccountPool.TurnEnd(cause: .usageLimit))
    }

    @Test func everythingSurvivesARoundTripThroughTheSetting() throws {
        var pool = PoolFixture.pool([PoolFixture.first, PoolFixture.second])
        pool.set(PoolFixture.third.id, member: true, of: ProfileID("client"))
        pool.autoPick = false
        pool.rotation = .automatic
        pool.recordLimit(on: first, cliReset: PoolFixture.cliReset, quotaReset: nil, at: now)
        pool.notePick(second)
        pool.notePick(first)

        let raw = try #require(pool.encoded())
        #expect(ClaudeAccountPool.decode(raw) == pool)
        #expect(raw.contains(#""rotation":"automatic""#))
        #expect(raw.contains(#""until":"2026-08-25T19:50:00Z""#))
    }

    @Test func aSettingThatCannotBeReadIsAnEmptyPoolThatAsks() {
        let read = ClaudeAccountPool.decode("not json")

        #expect(read == ClaudeAccountPool())
        #expect(read.rotation == .ask)
        #expect(read.autoPick)
    }

    @Test func anUnknownRotationKeepsTheMembers() {
        let read = ClaudeAccountPool.decode(#"{"rotation":"sometimes","members":[{"profile":"unified","accounts":["first"]}]}"#)

        #expect(read.rotation == .ask)
        #expect(read.members(of: .initial) == [first])
    }

    @Test(.scratchDirectory) func theStoreKeepsThePoolUnderItsKey() async throws {
        let store = try makeTestStore("pool-setting")
        var pool = PoolFixture.pool([PoolFixture.first])
        pool.recordLimit(on: first, cliReset: nil, quotaReset: nil, at: now)
        try await pool.save(to: store)

        #expect(try await store.setting("agents.claudePool") != nil)
        #expect(await ClaudeAccountPool.load(from: store) == pool)
    }
}
