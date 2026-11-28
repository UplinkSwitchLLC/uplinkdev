import Foundation

public struct ReviewPassSeam: Sendable {
    public var start: WorkspaceStarting
    public var wake: @Sendable (SessionID) async -> Void
    public var archive: @Sendable (WorkspaceID) async -> String?

    public init(
        start: @escaping WorkspaceStarting,
        wake: @escaping @Sendable (SessionID) async -> Void,
        archive: @escaping @Sendable (WorkspaceID) async -> String?
    ) {
        self.start = start
        self.wake = wake
        self.archive = archive
    }
}

public struct ReviewOrder: Sendable, Equatable {
    public var worker: Workspace
    public var reviewer: ReviewerRequest
    public var rounds: Int?
    public var focus: String?
    public var allowsSameModel: Bool
    public var nitsCount: Bool

    public init(
        worker: Workspace, reviewer: ReviewerRequest, rounds: Int? = nil, focus: String? = nil,
        allowsSameModel: Bool = false, nitsCount: Bool = false
    ) {
        self.worker = worker
        self.reviewer = reviewer
        self.rounds = rounds
        self.focus = focus
        self.allowsSameModel = allowsSameModel
        self.nitsCount = nitsCount
    }
}

public actor ReviewPass {
    public static let defaultTemplate = PromptRegistry.definition(for: .review).defaultTemplate

    let store: Store
    let seam: ReviewPassSeam
    let template: String
    private var advancing = false
    private var again = false
    private var held: [ReviewLoopID: ReviewLoopRecord] = [:]
    private var isLoaded = false
    private var stopping: Set<ReviewLoopID> = []

    public init(store: Store, seam: ReviewPassSeam, template: String = ReviewPass.defaultTemplate) {
        self.store = store
        self.seam = seam
        self.template = template
    }

    public func run() async {
        await advance()
        for await _ in store.changes(of: [.sessions, .workspaces]) {
            guard !Task.isCancelled else { return }
            await advance()
        }
    }

    public func record(_ id: ReviewLoopID) async -> ReviewLoopRecord? {
        await load()
        return held[id]
    }

    public func records() async -> [ReviewLoopRecord] {
        await load()
        return held.values.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    private func load() async {
        guard !isLoaded else { return }
        isLoaded = true
        for record in await ReviewLoopStore.all(in: store) { held[record.id] = record }
    }

    public func stop(_ id: ReviewLoopID) async -> ReviewLoopRecord? {
        guard let record = await record(id) else { return nil }
        guard !record.loop.isFinished else { return record }
        stopping.insert(id)
        await advance()
        return cache(id)
    }

    func add(_ record: ReviewLoopRecord) async -> ReviewLoopRecord? {
        await load()
        var record = record
        await save(&record)
        await advance()
        return cache(record.id)
    }

    public func advance() async {
        if advancing {
            again = true
            return
        }
        advancing = true
        repeat {
            again = false
            for record in await records() where !record.loop.isFinished || !record.reviewerArchived {
                await step(cache(record.id) ?? record)
            }
        } while again
        advancing = false
    }

    func step(_ stored: ReviewLoopRecord) async {
        var record = stored
        if let effect = record.outbox {
            record = await perform(effect, on: record)
            return
        }
        guard !record.loop.isFinished else {
            if !record.reviewerArchived { await tidy(record) }
            return
        }
        if stopping.remove(record.id) != nil {
            record = await apply(.cancelled, to: record)
            return
        }
        guard let event = await event(for: record) else { return }
        record = await apply(event, to: cache(record.id) ?? record)
    }

    func apply(_ event: ReviewLoop.Event, to stored: ReviewLoopRecord) async -> ReviewLoopRecord {
        var record = stored
        guard let effect = record.loop.handle(event) else { return record }
        record.outbox = effect
        await save(&record)
        return await perform(effect, on: record)
    }

    func cache(_ id: ReviewLoopID) -> ReviewLoopRecord? {
        held[id]
    }

    func save(_ record: inout ReviewLoopRecord) async {
        record.updatedAt = Date()
        held[record.id] = record
        try? await ReviewLoopStore.save(record, to: store)
    }
}
