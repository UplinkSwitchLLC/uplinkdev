import Foundation
import Testing
@testable import Core

@Suite("queue planner")
struct QueuePlannerTests {
    static let now = Date(timeIntervalSince1970: 1_795_000_000)
    static let project = RepoID("p")

    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    static func task(_ name: String, after: [String] = [], _ events: [QueuedTaskEvent] = []) -> QueuedTask {
        var task = QueuedTask(id: QueuedTaskID(name), projectID: project, prompt: name, dependsOn: after.map(QueuedTaskID.init))
        for event in events { task.apply(event, at: now) }
        return task
    }

    static func queue(_ tasks: [QueuedTask], _ settings: QueueSettings = QueueSettings()) -> TaskQueue {
        TaskQueue(tasks: tasks, settings: settings)
    }

    static func finished(_ id: String, at offset: TimeInterval, cost: Double = 0, failure: QueueFailureKind? = nil) -> (QueuedTaskID, QueuedTaskResult) {
        var result = QueuedTaskResult(id: QueuedTaskID(id))
        result.startedAt = now.addingTimeInterval(offset - 60)
        result.finishedAt = now.addingTimeInterval(offset)
        result.sessionCost = cost
        result.failure = failure
        return (QueuedTaskID(id), result)
    }

    static func facts(_ date: Date = now, subscription: Set<String> = [], parkedUntil: Date? = nil) -> QueueFacts {
        QueueFacts(
            now: date, subscriptionTasks: Set(subscription.map(QueuedTaskID.init)), claudeParkedUntil: parkedUntil, calendar: utc
        )
    }

    static let running = QueuedTaskEvent.started(WorkspaceID("w"))

    @Test("tasks start in queue order up to the concurrency limit")
    func concurrency() {
        let plan = QueuePlanner.plan(Self.queue([Self.task("a"), Self.task("b"), Self.task("c")]), results: [:], facts: Self.facts())
        #expect(plan.start == [QueuedTaskID("a"), QueuedTaskID("b")])
        let busy = QueuePlanner.plan(
            Self.queue([Self.task("a", [Self.running]), Self.task("b", [Self.running]), Self.task("c")]),
            results: [:], facts: Self.facts()
        )
        #expect(busy.start.isEmpty)
        #expect(busy.occupied == 2)
    }

    @Test("a dependant waits, starts when its dependency succeeded, and is blocked when it failed")
    func dependencies() {
        let waiting = QueuePlanner.plan(Self.queue([Self.task("a", [Self.running]), Self.task("b", after: ["a"])]), results: [:], facts: Self.facts())
        #expect(waiting.events[QueuedTaskID("b")] == .dependenciesPending([QueuedTaskID("a")]))
        #expect(waiting.start.isEmpty)

        let done = QueuePlanner.plan(
            Self.queue([Self.task("a", [Self.running, .succeeded]), Self.task("b", after: ["a"], [.dependenciesPending([QueuedTaskID("a")])])]),
            results: [:], facts: Self.facts()
        )
        #expect(done.events[QueuedTaskID("b")] == .dependenciesMet)
        #expect(done.start == [QueuedTaskID("b")])
    }

    @Test("a failure blocks its dependants and theirs in one pass, with the reason")
    func blockedPropagation() {
        let plan = QueuePlanner.plan(
            Self.queue([
                Self.task("a", [Self.running, .failed("red")]),
                Self.task("b", after: ["a"]),
                Self.task("c", after: ["b"]),
            ]),
            results: [:], facts: Self.facts()
        )
        #expect(plan.events[QueuedTaskID("b")] == .blocked("It depends on 'a', which failed."))
        #expect(plan.events[QueuedTaskID("c")] == .blocked("It depends on 'b', which is blocked."))
        #expect(plan.start.isEmpty)
    }

    @Test("a cancelled dependency blocks too")
    func cancelledDependency() {
        let plan = QueuePlanner.plan(Self.queue([Self.task("a", [.cancelled]), Self.task("b", after: ["a"])]), results: [:], facts: Self.facts())
        #expect(plan.events[QueuedTaskID("b")] == .blocked("It depends on 'a', which was cancelled."))
    }

    @Test("outside the time window nothing starts, and it says when the window opens")
    func window() {
        var settings = QueueSettings()
        settings.window = QueueWindow(startHour: 22, endHour: 7)
        let noon = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 12)) ?? Self.now
        let night = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 23)) ?? Self.now
        let early = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 6)) ?? Self.now
        let opens = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 22)) ?? Self.now
        let shut = QueuePlanner.plan(Self.queue([Self.task("a")], settings), results: [:], facts: Self.facts(noon))
        #expect(shut.halt == .outsideWindow(opens: opens))
        #expect(shut.start.isEmpty)
        #expect(QueuePlanner.plan(Self.queue([Self.task("a")], settings), results: [:], facts: Self.facts(night)).start.count == 1)
        #expect(QueuePlanner.plan(Self.queue([Self.task("a")], settings), results: [:], facts: Self.facts(early)).start.count == 1)
    }

    @Test("three failures in a row stop the queue, a success between them does not, and resuming resets the count")
    func breaker() {
        let tasks = [
            Self.task("a", [Self.running, .failed("x")]), Self.task("b", [Self.running, .failed("x")]),
            Self.task("c", [Self.running, .failed("x")]), Self.task("d"),
        ]
        let results = Dictionary(uniqueKeysWithValues: [Self.finished("a", at: -30), Self.finished("b", at: -20), Self.finished("c", at: -10)])
        #expect(QueuePlanner.plan(Self.queue(tasks), results: results, facts: Self.facts()).halt == .failureBreaker(3))

        var mixed = tasks
        mixed[1] = Self.task("b", [Self.running, .succeeded])
        #expect(QueuePlanner.plan(Self.queue(mixed), results: results, facts: Self.facts()).halt == nil)

        var resumed = QueueSettings()
        resumed.countingSince = Self.now.addingTimeInterval(-15)
        let plan = QueuePlanner.plan(Self.queue(tasks, resumed), results: results, facts: Self.facts())
        #expect(plan.halt == nil)
        #expect(plan.start == [QueuedTaskID("d")])
    }

    @Test("the spend ceiling stops new starts once the night's cost reaches it")
    func spendCeiling() {
        var settings = QueueSettings()
        settings.spendCeiling = 5
        let tasks = [Self.task("a", [Self.running, .succeeded]), Self.task("b")]
        let cheap = [Self.finished("a", at: -10, cost: 4.99)]
        #expect(QueuePlanner.plan(Self.queue(tasks, settings), results: Dictionary(uniqueKeysWithValues: cheap), facts: Self.facts()).halt == nil)
        let dear = [Self.finished("a", at: -10, cost: 5)]
        let plan = QueuePlanner.plan(Self.queue(tasks, settings), results: Dictionary(uniqueKeysWithValues: dear), facts: Self.facts())
        #expect(plan.halt == .spendCeiling(spent: 5, limit: 5))
        #expect(plan.start.isEmpty)
    }

    @Test("a gateway budget stop halts the queue with its sentence")
    func gatewayBudget() {
        var (id, result) = Self.finished("a", at: -10, failure: .gatewayBudget)
        result.note("budget spent")
        let plan = QueuePlanner.plan(
            Self.queue([Self.task("a", [Self.running, .failed("budget spent")]), Self.task("b")]),
            results: [id: result], facts: Self.facts()
        )
        #expect(plan.halt == .gatewayBudget("budget spent"))
    }

    @Test("a task waiting on the owner past the wait frees its slot")
    func ownerWait() {
        var result = QueuedTaskResult(id: QueuedTaskID("a"))
        result.needsOwnerSince = Self.now.addingTimeInterval(-60)
        var settings = QueueSettings(maxConcurrent: 1)
        let tasks = [Self.task("a", [Self.running]), Self.task("b")]
        #expect(QueuePlanner.plan(Self.queue(tasks, settings), results: [QueuedTaskID("a"): result], facts: Self.facts()).start.isEmpty)
        result.needsOwnerSince = Self.now.addingTimeInterval(-601)
        #expect(QueuePlanner.plan(Self.queue(tasks, settings), results: [QueuedTaskID("a"): result], facts: Self.facts()).start == [QueuedTaskID("b")])
        settings.ownerWait = 3_600
        #expect(QueuePlanner.plan(Self.queue(tasks, settings), results: [QueuedTaskID("a"): result], facts: Self.facts()).start.isEmpty)
    }

    @Test("a parked task resumes after its reset, and Claude tasks wait while the whole pool is limited")
    func parked() {
        let reset = Self.now.addingTimeInterval(600)
        let tasks = [Self.task("a", [Self.running, .parked(until: reset)]), Self.task("claude"), Self.task("codex")]
        let early = QueuePlanner.plan(Self.queue(tasks), results: [:], facts: Self.facts(subscription: ["a", "claude"], parkedUntil: reset))
        #expect(early.resume.isEmpty)
        #expect(early.start == [QueuedTaskID("codex")])
        let late = QueuePlanner.plan(Self.queue(tasks), results: [:], facts: Self.facts(reset.addingTimeInterval(1), subscription: ["a", "claude"]))
        #expect(late.resume == [QueuedTaskID("a")])
        #expect(late.start == [QueuedTaskID("claude")])
    }

    @Test("the queue is working while a task runs or one waits inside the window, and idle otherwise")
    func working() {
        #expect(!QueuePlanner.isWorking(Self.queue([]), results: [:], facts: Self.facts()))
        #expect(QueuePlanner.isWorking(Self.queue([Self.task("a")]), results: [:], facts: Self.facts()))
        #expect(QueuePlanner.isWorking(Self.queue([Self.task("a", [Self.running])]), results: [:], facts: Self.facts()))
        #expect(!QueuePlanner.isWorking(Self.queue([Self.task("a", [Self.running, .succeeded])]), results: [:], facts: Self.facts()))
        var settings = QueueSettings()
        settings.window = QueueWindow(startHour: 22, endHour: 7)
        let noon = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 12)) ?? Self.now
        #expect(!QueuePlanner.isWorking(Self.queue([Self.task("a")], settings), results: [:], facts: Self.facts(noon)))
    }
}

@Suite("queued task lifecycle")
struct QueuedTaskLifecycleTests {
    @Test("every event from every state")
    func table() {
        let ws = WorkspaceID("w")
        let date = Date(timeIntervalSince1970: 1)
        let states: [QueuedTaskState] = [
            .queued, .waiting(on: .dependencies([])), .waiting(on: .accountReset(date)), .running(ws), .verifying(attempt: 1),
            .reviewing(round: 1), .succeeded, .failed(reason: "x"), .blocked(reason: "x"), .cancelled,
        ]
        let rows: [(QueuedTaskEvent, [QueuedTaskState?])] = [
            (.started(ws), [.running(ws), nil, nil, nil, nil, nil, nil, nil, nil, nil]),
            (.turnEnded(attempt: 1), [nil, nil, nil, .verifying(attempt: 1), nil, nil, nil, nil, nil, nil]),
            (.retrying(ws), [nil, nil, nil, nil, .running(ws), nil, nil, nil, nil, nil]),
            (.reviewEnded(attempt: 2), [nil, nil, nil, nil, nil, .verifying(attempt: 2), nil, nil, nil, nil]),
            (.resumed(ws), [nil, nil, .running(ws), nil, nil, nil, nil, nil, nil, nil]),
            (.succeeded, [nil, nil, nil, .succeeded, .succeeded, .succeeded, .succeeded, nil, nil, nil]),
            (.failed("r"), [.failed(reason: "r"), .failed(reason: "r"), .failed(reason: "r"), .failed(reason: "r"), .failed(reason: "r"), .failed(reason: "r"), nil, nil, nil, nil]),
            (.blocked("b"), [.blocked(reason: "b"), .blocked(reason: "b"), nil, nil, nil, nil, nil, nil, .blocked(reason: "x"), nil]),
            (.cancelled, [.cancelled, .cancelled, .cancelled, .cancelled, .cancelled, .cancelled, nil, nil, nil, .cancelled]),
            (.requeued, [nil, nil, nil, nil, nil, nil, nil, .queued, .queued, .queued]),
        ]
        for (event, expected) in rows {
            for (state, wanted) in zip(states, expected) {
                let outcome = state.transition(on: event)
                switch wanted {
                case nil: #expect(outcome.isRefused, "\(event) from \(state)")
                case let target?:
                    #expect(outcome.destination == target || (outcome == .unchanged && state == target), "\(event) from \(state)")
                }
            }
        }
    }

    @Test("retries are held between 0 and 5, and the concurrency between 1 and 8")
    func caps() {
        #expect(QueuedTask(projectID: RepoID("p"), prompt: "x", maxRetries: 9).maxRetries == 5)
        #expect(QueuedTask(projectID: RepoID("p"), prompt: "x", maxRetries: -1).maxRetries == 0)
        #expect(QueueSettings(maxConcurrent: 0).maxConcurrent == 1)
        #expect(QueueSettings(maxConcurrent: 20).maxConcurrent == 8)
        #expect(QueueSettings().maxConcurrent == 2)
    }

    @Test("adding refuses a cycle, an unknown dependency and an empty prompt")
    func adding() {
        var queue = TaskQueue()
        let a = QueuedTask(id: QueuedTaskID("a"), projectID: RepoID("p"), prompt: "a")
        let b = QueuedTask(id: QueuedTaskID("b"), projectID: RepoID("p"), prompt: "b", dependsOn: [QueuedTaskID("a")])
        _ = queue.add(a)
        _ = queue.add(b)
        let missing = queue.add(QueuedTask(projectID: RepoID("p"), prompt: "c", dependsOn: [QueuedTaskID("z")]))
        #expect(missing == .failure(.unknownDependency(QueuedTaskID("z"))))
        var looped = a
        looped.dependsOn = [QueuedTaskID("b")]
        let cycle = queue.add(looped)
        guard case .failure(.cycle) = cycle else { Issue.record("a cycle was accepted"); return }
        let selfish = queue.add(QueuedTask(id: QueuedTaskID("s"), projectID: RepoID("p"), prompt: "s", dependsOn: [QueuedTaskID("s")]))
        guard case .failure(.cycle) = selfish else { Issue.record("a self dependency was accepted"); return }
        #expect(queue.add(QueuedTask(projectID: RepoID("p"), prompt: "  ")) == .failure(.emptyPrompt))
        #expect(queue.tasks.map(\.id) == [QueuedTaskID("a"), QueuedTaskID("b")])
    }

    @Test("a task added by a chat never runs wider than that chat")
    func ceiling() {
        let task = QueuedTask(projectID: RepoID("p"), prompt: "x", permissionCeiling: .acceptEdits)
        #expect(task.cappedMode(.bypassPermissions, on: .claudeCode) == .acceptEdits)
        #expect(task.cappedMode(.plan, on: .claudeCode) == .plan)
        #expect(task.cappedMode(nil, on: .claudeCode) == .acceptEdits)
        #expect(QueuedTask(projectID: RepoID("p"), prompt: "x").cappedMode(.bypassPermissions, on: .codex) == .bypassPermissions)
    }
}
