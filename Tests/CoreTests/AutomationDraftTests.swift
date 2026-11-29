import Foundation
import Testing
@testable import Core

@Suite("automation editor draft")
struct AutomationDraftTests {
    static let now = Date(timeIntervalSince1970: 1_795_000_000)

    static func draft() -> AutomationDraft {
        var draft = AutomationDraft(projectID: RepoID("p"))
        draft.name = " Morning triage "
        draft.prompt = "Triage the new issues"
        draft.timeZone = "America/New_York"
        return draft
    }

    @Test("a draft becomes an automation with its next run, and an automation becomes the same draft again")
    func roundTrip() throws {
        var draft = Self.draft()
        draft.kind = .weekly
        draft.days = [1, 5]
        draft.hour = 22
        draft.minute = 15
        draft.verifyCommand = "make test"
        let made = try draft.automation(replacing: nil, now: Self.now).get()
        #expect(made.name == "Morning triage")
        #expect(made.schedule == .weekly([1, 5], at: AutomationWallTime(hour: 22, minute: 15)))
        #expect(made.nextRunAt == made.schedule.next(after: Self.now, in: made.zone))
        var back = AutomationDraft(made)
        back.name = draft.name
        #expect(back.days == [1, 5])
        #expect(back.kind == .weekly)
        #expect(back.verifyCommand == "make test")
        let unchanged = try AutomationDraft(made).automation(replacing: made, now: Self.now.addingTimeInterval(86_400 * 30)).get()
        #expect(unchanged.nextRunAt == made.nextRunAt)
    }

    @Test("the preview describes the schedule and its next three runs, and a bad cron says why")
    func preview() throws {
        var draft = Self.draft()
        draft.kind = .cron
        draft.cron = "0 7 * * 1-5"
        let preview = try draft.preview(after: Self.now).get()
        #expect(preview.line == "At 07:00, on Monday to Friday, America/New_York")
        #expect(preview.next.count == 3)
        draft.cron = "0 7 * *"
        guard case .failure(.fieldCount(4)) = draft.preview(after: Self.now) else {
            Issue.record("a four field cron was accepted")
            return
        }
        draft.kind = .weekly
        draft.days = []
        guard case .failure = draft.automation(replacing: nil, now: Self.now) else {
            Issue.record("a weekly schedule with no days was accepted")
            return
        }
    }

    @Test("a cron schedule with no date in the next eight years is refused")
    func impossibleCronIsRefused() {
        var draft = Self.draft()
        draft.kind = .cron
        draft.cron = "0 0 31 2 *"
        let expected = "This schedule has no date in the next eight years. Please change it."
        guard case .failure(let refusal) = draft.automation(replacing: nil, now: Self.now) else {
            Issue.record("a cron schedule with no occurrence was accepted")
            return
        }
        #expect(refusal.sentence == expected)
        guard case .failure(.noDateInEightYears) = draft.preview(after: Self.now) else {
            Issue.record("the preview did not report the schedule trouble")
            return
        }
    }

    @Test("a cron schedule that occurs on leap day is accepted")
    func leapDayCronIsAccepted() throws {
        var draft = Self.draft()
        draft.kind = .cron
        draft.cron = "0 0 29 2 *"
        #expect(try draft.automation(replacing: nil, now: Self.now).get().nextRunAt != nil)
    }

    @Test("a preset wins over an agent and model, and a missing name or prompt is refused")
    func launchAndRefusals() throws {
        var draft = Self.draft()
        draft.preset = "Fast"
        draft.agent = .codex
        draft.model = "gpt-5.5"
        #expect(try draft.automation(replacing: nil, now: Self.now).get().launch == QueuedLaunch(preset: "Fast"))
        draft.preset = ""
        #expect(try draft.automation(replacing: nil, now: Self.now).get().launch == QueuedLaunch(agent: .codex, model: "gpt-5.5"))
        var explicit = try draft.automation(replacing: nil, now: Self.now).get()
        explicit.launch = QueuedLaunch(preset: "Fast", permissionMode: .plan)
        var renamed = AutomationDraft(explicit)
        renamed.name = "Renamed"
        #expect(try renamed.automation(replacing: explicit, now: Self.now).get().launch == explicit.launch)
        draft.name = "  "
        #expect((try? draft.automation(replacing: nil, now: Self.now).get()) == nil)
    }

    @Test("tonight lists the switched on automations due before the morning, soonest first")
    func tonight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let evening = try Date("2026-11-27T20:00:00Z", strategy: .iso8601)
        func make(_ name: String, _ schedule: AutomationSchedule, enabled: Bool = true) -> Automation {
            Automation(name: name, projectID: RepoID("p"), prompt: "x", schedule: schedule, timeZone: "UTC", enabled: enabled, createdAt: evening)
        }
        let late = make("late", .daily(AutomationWallTime(hour: 23, minute: 0)))
        let early = make("early", .daily(AutomationWallTime(hour: 2, minute: 0)))
        let off = make("off", .daily(AutomationWallTime(hour: 1, minute: 0)), enabled: false)
        let noon = make("noon", .daily(AutomationWallTime(hour: 12, minute: 0)))
        let listed = AutomationUpcoming.tonight([early, late, off, noon], now: evening, calendar: calendar)
        #expect(listed.map(\.0.name) == ["late", "early"])
    }
}
