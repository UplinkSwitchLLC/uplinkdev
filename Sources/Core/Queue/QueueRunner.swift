import Foundation

public struct QueueSnapshot: Sendable, Equatable {
    public var queue: TaskQueue
    public var results: [QueuedTaskID: QueuedTaskResult]
    public var halt: QueueHalt?
    public var isWorking: Bool

    public init(queue: TaskQueue = TaskQueue(), results: [QueuedTaskID: QueuedTaskResult] = [:], halt: QueueHalt? = nil, isWorking: Bool = false) {
        self.queue = queue
        self.results = results
        self.halt = halt
        self.isWorking = isWorking
    }
}

public actor QueueRunner {
    public static let systemClock: @Sendable () -> Date = { Date() }
    public static let tick: Duration = .seconds(60)
    public static let runnerName = "The overnight queue"

    let store: Store
    let effects: any QueueEffects
    let clock: @Sendable () -> Date
    var queue = TaskQueue()
    var results: [QueuedTaskID: QueuedTaskResult] = [:]
    var verifyingNow: Set<QueuedTaskID> = []
    var verifications: [QueuedTaskID: Task<Void, Never>] = [:]
    var lastHalt: QueueHalt?
    var followUp: Task<Void, Never>?
    private var isLoaded = false
    private var loading: Task<Void, Never>?
    private var recovered = false
    private var advancing = false
    private var again = false

    public init(store: Store, effects: any QueueEffects, clock: @escaping @Sendable () -> Date = QueueRunner.systemClock) {
        self.store = store
        self.effects = effects
        self.clock = clock
    }

    public func run() async {
        await advance()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [store] in
                for await _ in store.changes(of: [.sessions, .workspaces]) {
                    guard !Task.isCancelled else { return }
                    await self.advance()
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.tick)
                    await self.advance()
                }
            }
        }
    }

    public func snapshot() async -> QueueSnapshot {
        await load()
        let facts = await facts()
        let plan = QueuePlanner.plan(queue, results: results, facts: facts)
        return QueueSnapshot(
            queue: queue, results: results, halt: plan.halt,
            isWorking: QueuePlanner.isWorking(queue, results: results, facts: facts)
        )
    }

    public func settle() async {
        while true {
            if let pending = verifications.values.first {
                await pending.value
            } else if let next = followUp {
                followUp = nil
                await next.value
            } else {
                return
            }
        }
    }

    func load() async {
        guard !isLoaded else { return }
        if let loading {
            await loading.value
            return
        }
        let reading = Task { await self.readStored() }
        loading = reading
        await reading.value
    }

    private func readStored() async {
        let stored = await QueueStore.load(from: store)
        results = await QueueStore.results(for: stored, from: store)
        queue = stored
        isLoaded = true
    }

    public func add(_ task: QueuedTask) async -> Result<QueuedTask, TaskQueueRefusal> {
        await load()
        let added = queue.add(task)
        if case .success = added {
            await saveQueue()
            await advance()
        }
        return added
    }

    public func cancel(_ id: QueuedTaskID) async -> Result<QueuedTask, TaskQueueRefusal> {
        await load()
        guard let task = queue.task(id) else { return .failure(.unknownTask(id)) }
        guard !task.state.isFinished else { return .failure(.finished(id)) }
        var result = results[id] ?? QueuedTaskResult(id: id)
        if case .reviewing = task.state, let loop = result.review?.loopID { await effects.stopReview(loop) }
        if task.state.isLive, let chat = result.sessionID { await effects.stop(chat) }
        verifications[id]?.cancel()
        result.finishedAt = clock()
        result.note("Cancelled by the owner.")
        await save(result)
        queue.apply(.cancelled, to: id, at: clock())
        await saveQueue()
        await advance()
        return .success(queue.task(id) ?? task)
    }

    public func requeue(_ id: QueuedTaskID) async {
        await load()
        guard queue.apply(.requeued, to: id, at: clock()).moves else { return }
        results[id] = nil
        try? await QueueStore.forget(id, in: store)
        await saveQueue()
        await advance()
    }

    public func remove(_ id: QueuedTaskID) async {
        await load()
        guard let task = queue.task(id), task.state.isFinished || task.state == .queued else { return }
        queue.remove(id)
        results[id] = nil
        try? await QueueStore.forget(id, in: store)
        await saveQueue()
        await advance()
    }

    public func move(_ id: QueuedTaskID, to index: Int) async {
        await load()
        queue.move(id, to: index)
        await saveQueue()
    }

    public func update(_ settings: QueueSettings) async {
        await load()
        queue.settings = settings
        await saveQueue()
        await advance()
    }

    public func resume() async {
        await load()
        queue.settings.countingSince = clock()
        lastHalt = nil
        await saveQueue()
        await advance()
    }

    public func markSeen() async {
        await load()
        queue.settings.lastSeen = clock()
        await saveQueue()
    }

    public func owns(_ workspace: WorkspaceID) async -> Bool {
        await load()
        return queue.tasks.contains { task in
            !task.state.isFinished && results[task.id]?.workspaceID == workspace
        }
    }

    public func movesOnLimit() async -> Bool {
        await load()
        return queue.settings.movesOnLimit
    }

    public func advance() async {
        if advancing {
            again = true
            return
        }
        advancing = true
        await load()
        repeat {
            again = false
            if !recovered {
                recovered = true
                await recover()
            }
            for task in queue.tasks where task.state.isLive {
                await step(task.id)
            }
            await schedule()
        } while again
        advancing = false
    }

    func facts() async -> QueueFacts {
        let presets = await ModelPresetList.load(from: store)
        let subscription = Set(queue.tasks.filter { Self.runsOnSubscription($0, presets: presets) }.map(\.id))
        let pool = await ClaudeAccountPool.load(from: store)
        return QueueFacts(now: clock(), subscriptionTasks: subscription, claudeParkedUntil: Self.everyMemberLimited(pool, at: clock()))
    }

    static func runsOnSubscription(_ task: QueuedTask, presets: ModelPresetList) -> Bool {
        guard case .success(let choice) = task.launch.resolved(in: presets) else { return false }
        return (choice.agent ?? .claudeCode) == ClaudeAccountPool.provider
            && !GatewayModelName.isGateway(choice.model ?? AppDefaults.fallbackModel)
    }

    static func everyMemberLimited(_ pool: ClaudeAccountPool, at now: Date) -> Date? {
        let accounts = pool.members.flatMap(\.accounts)
        guard !accounts.isEmpty else { return nil }
        let resets = accounts.map { pool.cooldown(of: $0, at: now)?.until }
        guard resets.allSatisfy({ $0 != nil }) else { return nil }
        return resets.compactMap { $0 }.min()
    }

    func schedule() async {
        let facts = await facts()
        let plan = QueuePlanner.plan(queue, results: results, facts: facts)
        if !plan.events.isEmpty {
            for (id, event) in plan.events { queue.apply(event, to: id, at: facts.now) }
            await saveQueue()
        }
        await notice(plan.halt)
        for id in plan.resume { await resumeParked(id) }
        for id in plan.start { await begin(id) }
    }

    private func notice(_ halt: QueueHalt?) async {
        defer { lastHalt = halt }
        guard let halt, halt != lastHalt, halt.stopsTheNight else { return }
        await effects.notify(QueueNotice(
            kind: .halted, title: FleetBriefing.haltTitle, sentence: FleetBriefing.haltSentence(halt)
        ))
    }

    func saveQueue() async {
        try? await QueueStore.save(queue, to: store)
    }

    func save(_ result: QueuedTaskResult) async {
        results[result.id] = result
        try? await QueueStore.save(result, to: store)
    }

    func result(_ id: QueuedTaskID) -> QueuedTaskResult {
        results[id] ?? QueuedTaskResult(id: id)
    }
}
