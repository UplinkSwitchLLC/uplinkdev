import Foundation

public typealias AutomationKeeperReaching = @Sendable () async -> AutomationKeeper?

public actor AutomationKeeper {
    public typealias Enqueue = @Sendable (QueuedTask) async -> Result<QueuedTask, TaskQueueRefusal>

    public static let tick: Duration = .seconds(60)
    public static let notReady = "UplinkDev's automations are not running yet. Try again in a moment."

    let store: Store
    let enqueue: Enqueue
    let clock: @Sendable () -> Date
    public private(set) var lastWake: Date?
    private var passing = false

    public init(store: Store, enqueue: @escaping Enqueue, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.enqueue = enqueue
        self.clock = clock
    }

    public func run() async {
        while !Task.isCancelled {
            await pass()
            try? await Task.sleep(for: Self.tick)
        }
    }

    public func woke() {
        lastWake = clock()
    }

    @discardableResult
    public func pass() async -> [AutomationRun] {
        guard !passing else { return [] }
        passing = true
        defer { passing = false }
        let now = clock()
        let automations = await AutomationStore.load(from: store)
        guard !automations.isEmpty else { return [] }
        let projects = (try? await store.repos()) ?? []
        let verdicts = AutomationScheduler.decide(automations, now: now, lastWake: lastWake, projects: projects)
        var runs: [AutomationRun] = []
        for verdict in verdicts {
            guard await AutomationStore.advance([verdict], in: store).contains(verdict.before.id) else { continue }
            let run: AutomationRun
            switch verdict.decision {
            case .notDue, .held:
                continue
            case let .skip(occurrence, skip):
                run = AutomationRun(automationID: verdict.before.id, occurrence: occurrence, decidedAt: now, outcome: .skipped(skip))
            case .run(let occurrence):
                run = await start(verdict.before, occurrence: occurrence, at: now)
            }
            await AutomationRunLog.append([run], to: store)
            runs.append(run)
        }
        return runs
    }

    public func runNow(_ id: AutomationID) async -> Result<AutomationRun, AutomationRefusal> {
        let now = clock()
        guard let automation = await AutomationStore.load(from: store).first(where: { $0.id == id }) else {
            return .failure(AutomationRefusal("There is no automation '\(id.rawValue)'."))
        }
        let project = try? await store.repo(id: automation.projectID)
        let run: AutomationRun
        if project == nil {
            run = AutomationRun(automationID: id, occurrence: now, decidedAt: now, outcome: .skipped(.projectGone))
        } else {
            run = await start(automation, occurrence: now, at: now)
            _ = try? await AutomationStore.change(in: store) { list in
                guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
                list[index].lastRunAt = now
                return true
            }
        }
        await AutomationRunLog.append([run], to: store)
        if case .skipped(let skip) = run.outcome { return .failure(AutomationRefusal(skip.sentence)) }
        return .success(run)
    }

    private func start(_ automation: Automation, occurrence: Date, at now: Date) async -> AutomationRun {
        let outcome: AutomationRunOutcome
        switch await enqueue(automation.task(at: now)) {
        case .success(let task): outcome = .queued(task.id)
        case .failure(let refusal): outcome = .failed(refusal.sentence)
        }
        return AutomationRun(automationID: automation.id, occurrence: occurrence, decidedAt: now, outcome: outcome)
    }
}
