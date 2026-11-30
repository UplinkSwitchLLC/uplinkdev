import Testing
@testable import Core

@Suite("One line per account on the Agents settings page")
struct AgentAccountListReadingTests {
    @Test("a pool member says what the pool knows of it")
    func poolMembers() {
        let ready = AgentAccountListReading.reading(session: "Signed in", expires: "1 Dec", poolStatus: "Ready", isMember: true, isLimited: false)
        #expect(ready == AgentAccountListReading.Reading(text: "Ready", tone: .ready))
        let busy = AgentAccountListReading.reading(
            session: "Signed in", expires: nil, poolStatus: "Active in 2 workspaces", isMember: true, isLimited: false
        )
        #expect(busy == AgentAccountListReading.Reading(text: "Active in 2 workspaces", tone: .busy))
        let limited = AgentAccountListReading.reading(
            session: "Signed in", expires: nil, poolStatus: "Rate-limited until 15:40, resets in 47 min",
            isMember: true, isLimited: true
        )
        #expect(limited.tone == .warning)
        #expect(limited.text.hasPrefix("Rate-limited until 15:40"))
    }

    @Test("a member whose sign-in has gone says that before anything the pool would say")
    func signedOutMember() {
        let gone = AgentAccountListReading.reading(session: "Not signed in", expires: nil, poolStatus: "Ready", isMember: true, isLimited: false)
        #expect(gone == AgentAccountListReading.Reading(text: "Not signed in", tone: .warning))
    }

    @Test("an account outside the pool, or of another agent, reads its session and when it expires")
    func sessions() {
        let outside = AgentAccountListReading.reading(
            session: "Signed in", expires: "12 Dec 2026", poolStatus: "Not in the pool", isMember: false, isLimited: false
        )
        #expect(outside == AgentAccountListReading.Reading(text: "Signed in \u{00B7} expires 12 Dec 2026", tone: .ready))
        let unknown = AgentAccountListReading.reading(session: "Not confirmed", expires: "", poolStatus: nil, isMember: false, isLimited: false)
        #expect(unknown == AgentAccountListReading.Reading(text: "Not confirmed", tone: .quiet))
        let missing = AgentAccountListReading.reading(
            session: "Folder missing", expires: "12 Dec 2026", poolStatus: nil, isMember: false, isLimited: false
        )
        #expect(missing == AgentAccountListReading.Reading(text: "Folder missing", tone: .warning))
    }

    @Test("the header counts the accounts, and the pool only where there is one")
    func summary() {
        #expect(AgentAccountListReading.summary(accounts: 4, inPool: 3) == "4 accounts \u{00B7} 3 in the pool")
        #expect(AgentAccountListReading.summary(accounts: 1, inPool: nil) == "1 account")
        #expect(AgentAccountListReading.summary(accounts: 0, inPool: 0) == "")
        #expect(AgentAccountListReading.plan("max") == "Max")
        #expect(AgentAccountListReading.emptyTitle(for: .codex) == "No Codex account on this Mac yet")
    }
}
