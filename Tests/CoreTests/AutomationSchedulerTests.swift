import Foundation
import Testing
@testable import Core

@Suite("automation scheduler")
struct AutomationSchedulerTests {
    static let start = Date(timeIntervalSince1970: 1_795_000_000)
    static let project = Repo(id: RepoID("p"), name: "ember", path: "/tmp/ember")

    static func automation(_ schedule: AutomationSchedule = .hourly(minute: 0), grace: Int = 720, enabled: Bool = true) -> Automation {
        Automation(
            id: AutomationID("a"), name: "nightly", projectID: project.id, prompt: "Bump the dependencies",
            schedule: schedule, timeZone: "UTC", enabled: enabled, graceMinutes: grace, createdAt: start
        )
    }

    static func decide(_ automation: Automation, at now: Date, lastWake: Date? = nil, projects: [Repo] = [project]) -> AutomationVerdict {
        AutomationScheduler.decide([automation], now: now, lastWake: lastWake, projects: projects)[0]
    }

    @Test("before its time an automation is not due and nothing about it changes")
    func notDue() throws {
        let automation = Self.automation()
        let next = try #require(automation.nextRunAt)
        let verdict = Self.decide(automation, at: next.addingTimeInterval(-1))
        #expect(verdict.decision == .notDue)
        #expect(verdict.after == automation)
    }

    @Test("a due automation makes one run for its occurrence and moves on to the next")
    func due() throws {
        let automation = Self.automation()
        let next = try #require(automation.nextRunAt)
        let now = next.addingTimeInterval(300)
        let verdict = Self.decide(automation, at: now)
        #expect(verdict.decision == .run(occurrence: next))
        #expect(verdict.after.nextRunAt == next.addingTimeInterval(3_600))
        #expect(verdict.after.lastRunAt == now)
    }

    @Test("however many were missed inside the grace, one pass makes one run, for the latest")
    func onePerPass() throws {
        let automation = Self.automation()
        let next = try #require(automation.nextRunAt)
        let now = next.addingTimeInterval(5 * 3_600 + 300)
        let verdict = Self.decide(automation, at: now)
        #expect(verdict.decision == .run(occurrence: next.addingTimeInterval(5 * 3_600)))
        #expect(verdict.after.nextRunAt == next.addingTimeInterval(6 * 3_600))
        let again = Self.decide(verdict.after, at: now)
        #expect(again.decision == .notDue)
    }

    @Test("an occurrence older than the grace is recorded as missed and the schedule moves on")
    func missed() throws {
        let automation = Self.automation(.daily(AutomationWallTime(hour: 9, minute: 0)), grace: 60)
        let next = try #require(automation.nextRunAt)
        let now = next.addingTimeInterval(2 * 86_400 + 3 * 3_600)
        let verdict = Self.decide(automation, at: now)
        #expect(verdict.decision == .skip(occurrence: next.addingTimeInterval(2 * 86_400), .missed))
        #expect(verdict.after.nextRunAt == next.addingTimeInterval(3 * 86_400))
        #expect(verdict.after.lastRunAt == nil)
    }

    @Test("for two minutes after a wake nothing runs, and then it does")
    func wakeHold() throws {
        let automation = Self.automation()
        let next = try #require(automation.nextRunAt)
        let now = next.addingTimeInterval(60)
        let woke = now.addingTimeInterval(-60)
        let held = Self.decide(automation, at: now, lastWake: woke)
        #expect(held.decision == .held(until: woke.addingTimeInterval(AutomationScheduler.wakeHold)))
        #expect(held.after == automation)
        let later = Self.decide(automation, at: now.addingTimeInterval(61), lastWake: woke)
        #expect(later.decision == .run(occurrence: next))
    }

    @Test("a switched off automation, or one whose project is gone or hidden, records a skip with the reason")
    func refusals() throws {
        let next = try #require(Self.automation().nextRunAt)
        let now = next.addingTimeInterval(60)
        #expect(Self.decide(Self.automation(enabled: false), at: now).decision == .skip(occurrence: next, .disabled))
        #expect(Self.decide(Self.automation(), at: now, projects: []).decision == .skip(occurrence: next, .projectGone))
        var hidden = Self.project
        hidden.hidden = true
        #expect(Self.decide(Self.automation(), at: now, projects: [hidden]).decision == .skip(occurrence: next, .projectHidden))
        #expect(Self.decide(Self.automation(enabled: false), at: now).after.nextRunAt == next.addingTimeInterval(3_600))
    }

    @Test("an automation with no next run is given one and is not due")
    func unscheduled() {
        var automation = Self.automation()
        automation.nextRunAt = nil
        let now = Self.start.addingTimeInterval(10)
        let verdict = Self.decide(automation, at: now)
        #expect(verdict.decision == .notDue)
        #expect(verdict.after.nextRunAt == automation.schedule.next(after: now, in: automation.zone))
    }
}
