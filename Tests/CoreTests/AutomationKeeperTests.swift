import Foundation
import Testing
@testable import Core

@Suite("automation keeper", .tags(.persistence), .scratchDirectory)
struct AutomationKeeperTests {
    private static func closedWindow(at date: Date) -> QueueWindow {
        let hour = Calendar.current.component(.hour, from: date)
        return QueueWindow(startHour: (hour + 2) % 24, endHour: (hour + 3) % 24)
    }

    private static func rig(_ label: String) async throws -> (QueueRig, AutomationKeeper) {
        let probe = QueueClock()
        let rig = try await QueueRig.make(label, settings: QueueSettings(window: closedWindow(at: probe.now)))
        let runner = rig.runner
        let keeper = AutomationKeeper(store: rig.store, enqueue: { await runner.add($0) }, clock: rig.clock.reading)
        return (rig, keeper)
    }

    private static func automation(in rig: QueueRig, grace: Int = 720) -> Automation {
        Automation(
            name: "Nightly bump", projectID: rig.repo.id, prompt: "Bump the dependencies", verifyCommand: "make test",
            schedule: .hourly(minute: 0), timeZone: "UTC", graceMinutes: grace, createdAt: rig.clock.now
        )
    }

    private static func dueNow(_ rig: QueueRig, _ automation: Automation) throws {
        let next = try #require(automation.nextRunAt)
        rig.clock.advance(next.timeIntervalSince(rig.clock.now) + 60)
    }

    @Test("a due automation adds one task to the queue, marked as its own, and it starts outside the queue's hours")
    func handOff() async throws {
        let (rig, keeper) = try await Self.rig("auto-handoff")
        let automation = Self.automation(in: rig)
        try await AutomationStore.change(in: rig.store) { $0.append(automation) }
        let plain = QueuedTask(projectID: rig.repo.id, prompt: "Waits for the window")
        _ = await rig.runner.add(plain)
        try Self.dueNow(rig, automation)

        let runs = await keeper.pass()
        await rig.runner.settle()
        #expect(runs.count == 1)
        guard case .queued(let taskID) = runs.first?.outcome else {
            Issue.record("no task was queued: \(runs)")
            return
        }
        let snapshot = await rig.runner.snapshot()
        let task = try #require(snapshot.queue.task(taskID))
        #expect(task.automation == automation.id)
        #expect(task.verification?.command == "make test")
        #expect(task.state != .queued)
        #expect(snapshot.queue.task(plain.id)?.state == .queued)
        #expect(await rig.effects.started.count == 1)
        guard case .outsideWindow = snapshot.halt else {
            Issue.record("the window was not closed: \(String(describing: snapshot.halt))")
            return
        }

        #expect(await keeper.pass().isEmpty)
        let saved = await AutomationStore.load(from: rig.store)
        #expect(saved.first?.nextRunAt == automation.nextRunAt?.addingTimeInterval(3_600))
        #expect(saved.first?.lastRunAt == rig.clock.now)
        #expect(await AutomationRunLog.runs(of: automation.id, from: rig.store).count == 1)
    }

    @Test("a task added while the queue is still loading is kept beside the stored ones")
    func addDuringLoad() async throws {
        let rig = try await QueueRig.make("auto-load-race")
        let stored = QueuedTask(projectID: rig.repo.id, prompt: "Stored before launch")
        try await QueueStore.save(TaskQueue(tasks: [stored], settings: QueueSettings(window: Self.closedWindow(at: rig.clock.now))), to: rig.store)
        let runner = rig.restarted().runner
        let added = QueuedTask(projectID: rig.repo.id, prompt: "Added by an automation")
        async let first = runner.snapshot()
        async let second = runner.add(added)
        _ = await (first, second)
        let ids = Set(await runner.snapshot().queue.tasks.map(\.id))
        #expect(ids == [stored.id, added.id])
    }

    @Test("a missed run is recorded without touching the queue")
    func missed() async throws {
        let (rig, keeper) = try await Self.rig("auto-missed")
        let automation = Self.automation(in: rig, grace: 30)
        try await AutomationStore.change(in: rig.store) { $0.append(automation) }
        try Self.dueNow(rig, automation)
        rig.clock.advance(3_600 * 3 - 1_800)
        let runs = await keeper.pass()
        #expect(runs.map(\.outcome) == [.skipped(.missed)])
        #expect(await rig.runner.snapshot().queue.tasks.isEmpty)
    }

    @Test("after a wake nothing is queued for two minutes")
    func wake() async throws {
        let (rig, keeper) = try await Self.rig("auto-wake")
        let automation = Self.automation(in: rig)
        try await AutomationStore.change(in: rig.store) { $0.append(automation) }
        try Self.dueNow(rig, automation)
        await keeper.woke()
        #expect(await keeper.pass().isEmpty)
        rig.clock.advance(121)
        #expect(await keeper.pass().count == 1)
    }

    @Test("run now skips the schedule but still goes through the queue")
    func runNow() async throws {
        let (rig, keeper) = try await Self.rig("auto-now")
        let automation = Self.automation(in: rig)
        try await AutomationStore.change(in: rig.store) { $0.append(automation) }
        let run = try await keeper.runNow(automation.id).get()
        guard case .queued(let taskID) = run.outcome else {
            Issue.record("run now queued nothing")
            return
        }
        #expect(await rig.runner.snapshot().queue.task(taskID)?.automation == automation.id)
        #expect(await AutomationStore.load(from: rig.store).first?.nextRunAt == automation.nextRunAt)
        guard case .failure = await keeper.runNow(AutomationID("nobody")) else {
            Issue.record("ran an automation that does not exist")
            return
        }
    }

    @Test("history keeps the last 100 runs of each automation")
    func cap() {
        let one = AutomationID("one")
        let two = AutomationID("two")
        let base = Date(timeIntervalSince1970: 0)
        let runs = (0..<130).map {
            AutomationRun(automationID: one, occurrence: base.addingTimeInterval(Double($0)), decidedAt: base, outcome: .skipped(.missed))
        } + [AutomationRun(automationID: two, occurrence: base, decidedAt: base, outcome: .failed("x"))]
        let kept = AutomationRunLog.capped(runs)
        #expect(kept.filter { $0.automationID == one }.count == AutomationRunLog.cap)
        #expect(kept.first?.occurrence == base.addingTimeInterval(30))
        #expect(kept.contains { $0.automationID == two })
    }

    @Test("automations and runs survive a round trip through the store, and the queue reads tasks saved before automations")
    func roundTrip() async throws {
        let store = try makeTestStore("auto-round-trip")
        let automation = Automation(
            name: "Morning triage", projectID: RepoID("p"), prompt: "Triage the issues",
            launch: QueuedLaunch(preset: "Fast"), baseBranch: "develop", openPullRequest: true,
            schedule: try AutomationSchedule.parse("0 7 * * 1-5").get(), timeZone: "America/New_York"
        )
        try await AutomationStore.change(in: store) { $0.append(automation) }
        #expect(await AutomationStore.load(from: store) == [automation])
        let run = AutomationRun(automationID: automation.id, occurrence: Date(), decidedAt: Date(), outcome: .queued(QueuedTaskID("t")))
        await AutomationRunLog.append([run], to: store)
        #expect(await AutomationRunLog.load(from: store) == [run])
        await AutomationRunLog.forget(automation.id, in: store)
        #expect(await AutomationRunLog.load(from: store).isEmpty)

        let old = QueuedTask(projectID: RepoID("p"), prompt: "From before")
        var fields = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        fields["automation"] = nil
        let decoded = try JSONDecoder().decode(QueuedTask.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(decoded.automation == nil)
        #expect(decoded.id == old.id)
    }

    @Test("the planner starts an automation's task outside the window and holds every other")
    func plannerBypass() {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let hour = calendar.component(.hour, from: now)
        let window = QueueWindow(startHour: (hour + 2) % 24, endHour: (hour + 3) % 24)
        let plain = QueuedTask(id: QueuedTaskID("plain"), projectID: RepoID("p"), prompt: "plain")
        let scheduled = QueuedTask(id: QueuedTaskID("auto"), projectID: RepoID("p"), prompt: "auto", automation: AutomationID("a"))
        let plan = QueuePlanner.plan(
            TaskQueue(tasks: [plain, scheduled], settings: QueueSettings(window: window)), results: [:],
            facts: QueueFacts(now: now, calendar: calendar)
        )
        #expect(plan.start == [scheduled.id])
        #expect(QueuePlanner.isWorking(
            TaskQueue(tasks: [scheduled], settings: QueueSettings(window: window)), results: [:], facts: QueueFacts(now: now, calendar: calendar)
        ))
        #expect(!QueuePlanner.isWorking(
            TaskQueue(tasks: [plain], settings: QueueSettings(window: window)), results: [:], facts: QueueFacts(now: now, calendar: calendar)
        ))
        let broken = QueuePlanner.plan(
            TaskQueue(tasks: [scheduled], settings: QueueSettings(window: window, spendCeiling: 1)),
            results: [QueuedTaskID("old"): {
                var result = QueuedTaskResult(id: QueuedTaskID("old"))
                result.startedAt = now
                result.sessionCost = 5
                return result
            }()],
            facts: QueueFacts(now: now, calendar: calendar)
        )
        #expect(broken.start.isEmpty)
    }
}
