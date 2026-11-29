import Foundation

public enum QueueHalt: Sendable, Hashable {
    case outsideWindow(opens: Date)
    case failureBreaker(Int)
    case spendCeiling(spent: Double, limit: Double)
    case gatewayBudget(String)

    public var stopsTheNight: Bool {
        if case .outsideWindow = self { return false }
        return true
    }
}

public struct QueueFacts: Sendable {
    public var now: Date
    public var subscriptionTasks: Set<QueuedTaskID>
    public var claudeParkedUntil: Date?
    public var calendar: Calendar

    public init(
        now: Date, subscriptionTasks: Set<QueuedTaskID> = [], claudeParkedUntil: Date? = nil,
        calendar: Calendar = .current
    ) {
        self.now = now
        self.subscriptionTasks = subscriptionTasks
        self.claudeParkedUntil = claudeParkedUntil
        self.calendar = calendar
    }
}

public struct QueuePlan: Sendable, Equatable {
    public var events: [QueuedTaskID: QueuedTaskEvent] = [:]
    public var start: [QueuedTaskID] = []
    public var resume: [QueuedTaskID] = []
    public var halt: QueueHalt?
    public var occupied = 0
    public var spent: Double = 0

    public init() {}
}

public enum QueuePlanner {
    public static func plan(_ queue: TaskQueue, results: [QueuedTaskID: QueuedTaskResult], facts: QueueFacts) -> QueuePlan {
        var plan = QueuePlan()
        var working = queue
        plan.events = dependencyEvents(&working, at: facts.now)
        plan.occupied = occupied(working, results: results, settings: queue.settings, now: facts.now)
        plan.spent = spent(results, since: queue.settings.countingSince)
        plan.halt = halt(queue, results: results, spent: plan.spent, facts: facts)
        let windowOnly: Bool
        switch plan.halt {
        case nil: windowOnly = false
        case .outsideWindow: windowOnly = true
        default: return plan
        }

        var free = queue.settings.maxConcurrent - plan.occupied
        for task in working.tasks where free > 0 && (!windowOnly || task.automation != nil) {
            switch task.state {
            case .waiting(.accountReset(let until)) where until <= facts.now:
                plan.resume.append(task.id)
                free -= 1
            case .queued:
                if facts.subscriptionTasks.contains(task.id), let parked = facts.claudeParkedUntil, parked > facts.now {
                    continue
                }
                plan.start.append(task.id)
                free -= 1
            default:
                continue
            }
        }
        return plan
    }

    static func dependencyEvents(_ queue: inout TaskQueue, at now: Date) -> [QueuedTaskID: QueuedTaskEvent] {
        var events: [QueuedTaskID: QueuedTaskEvent] = [:]
        var changed = true
        var rounds = 0
        while changed, rounds <= queue.tasks.count {
            changed = false
            rounds += 1
            for task in queue.tasks where !task.dependsOn.isEmpty {
                guard let event = dependencyEvent(for: task, in: queue) else { continue }
                if queue.apply(event, to: task.id, at: now).moves {
                    events[task.id] = event
                    changed = true
                }
            }
        }
        return events
    }

    static func dependencyEvent(for task: QueuedTask, in queue: TaskQueue) -> QueuedTaskEvent? {
        switch task.state {
        case .queued, .waiting(.dependencies): break
        default: return nil
        }
        var pending: [QueuedTaskID] = []
        for id in task.dependsOn {
            guard let dependency = queue.task(id) else {
                return .blocked("A task it depends on is no longer in the queue.")
            }
            switch dependency.state {
            case .succeeded: continue
            case .failed, .blocked, .cancelled:
                return .blocked(blockedSentence(dependency))
            default: pending.append(id)
            }
        }
        return pending.isEmpty ? .dependenciesMet : .dependenciesPending(pending)
    }

    public static func blockedSentence(_ dependency: QueuedTask) -> String {
        let what: String
        switch dependency.state {
        case .cancelled: what = "was cancelled"
        case .blocked: what = "is blocked"
        default: what = "failed"
        }
        return "It depends on '\(dependency.title)', which \(what)."
    }

    public static func occupied(
        _ queue: TaskQueue, results: [QueuedTaskID: QueuedTaskResult], settings: QueueSettings, now: Date
    ) -> Int {
        queue.tasks.filter { task in
            guard task.state.isLive else { return false }
            guard let since = results[task.id]?.needsOwnerSince else { return true }
            return now.timeIntervalSince(since) < settings.ownerWait
        }.count
    }

    public static func spent(_ results: [QueuedTaskID: QueuedTaskResult], since: Date?) -> Double {
        results.values.filter { result in
            guard let started = result.startedAt else { return false }
            return since.map { started >= $0 } ?? true
        }.reduce(0) { $0 + $1.cost }
    }

    public static func consecutiveFailures(_ results: [QueuedTaskID: QueuedTaskResult], queue: TaskQueue, since: Date?) -> Int {
        let finished = queue.tasks.compactMap { task -> (Date, Bool)? in
            guard let ended = results[task.id]?.finishedAt, since.map({ ended >= $0 }) ?? true else { return nil }
            switch task.state {
            case .succeeded: return (ended, true)
            case .failed: return (ended, false)
            default: return nil
            }
        }.sorted { $0.0 < $1.0 }
        return finished.reversed().prefix { !$0.1 }.count
    }

    static func budgetHalt(_ settings: QueueSettings, results: [QueuedTaskID: QueuedTaskResult]) -> QueueHalt? {
        let counted = results.values.filter { result in
            guard let ended = result.finishedAt else { return false }
            return settings.countingSince.map { ended >= $0 } ?? true
        }
        if let budget = counted.filter({ $0.failure == .gatewayBudget }).max(by: { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }) {
            return .gatewayBudget(budget.notes.last ?? "The gateway's daily budget is spent.")
        }
        return nil
    }

    public static func halt(_ queue: TaskQueue, results: [QueuedTaskID: QueuedTaskResult], spent: Double, facts: QueueFacts) -> QueueHalt? {
        let settings = queue.settings
        if let budget = budgetHalt(settings, results: results) { return budget }
        let failures = consecutiveFailures(results, queue: queue, since: settings.countingSince)
        if failures >= settings.failureBreaker { return .failureBreaker(failures) }
        if let limit = settings.spendCeiling, spent >= limit { return .spendCeiling(spent: spent, limit: limit) }
        if let window = settings.window, !window.contains(facts.now, calendar: facts.calendar) {
            return .outsideWindow(opens: window.nextOpening(after: facts.now, calendar: facts.calendar))
        }
        return nil
    }

    public static func isWorking(_ queue: TaskQueue, results: [QueuedTaskID: QueuedTaskResult], facts: QueueFacts) -> Bool {
        if queue.tasks.contains(where: { $0.state.isLive }) { return true }
        guard queue.tasks.contains(where: { !$0.state.isFinished }) else { return false }
        switch halt(queue, results: results, spent: spent(results, since: queue.settings.countingSince), facts: facts) {
        case nil: return true
        case .outsideWindow: return queue.tasks.contains { $0.automation != nil && !$0.state.isFinished }
        default: return false
        }
    }
}
