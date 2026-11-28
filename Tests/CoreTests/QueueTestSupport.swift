import Foundation
import Synchronization
import Testing
@testable import Core

final class QueueClock: Sendable {
    private let current: Mutex<Date>

    init(_ date: Date = Date(timeIntervalSince1970: 1_795_000_000)) {
        current = Mutex(date)
    }

    var now: Date { current.withLock { $0 } }

    func advance(_ seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    var reading: @Sendable () -> Date { { [self] in now } }
}

actor FakeQueueEffects: QueueEffects {
    let store: Store
    var agent: AgentKind = .claudeCode
    var model = "opus"
    var account: AgentAccountID?
    var outcomes: [Int32] = []
    var started: [AgentWorkspaceOrder] = []
    var woken: [SessionID] = []
    var stopped: [SessionID] = []
    var verified: [String] = []
    var notices: [QueueNotice] = []
    var reviews: [ReviewLoopID: ReviewLoopRecord] = [:]
    var reviewOrders: [ReviewOrder] = []
    var stoppedReviews: [ReviewLoopID] = []
    var opened: [(String, String)] = []
    var refusal: String?

    init(store: Store) { self.store = store }

    func script(_ statuses: [Int32]) { outcomes = statuses }

    func use(agent: AgentKind, model: String, account: AgentAccountID? = nil) async throws {
        self.agent = agent
        self.model = model
        self.account = account
        for name in ["one", "two"] {
            try await store.add(AgentAccountRow(
                id: AgentAccountID(name), provider: .claudeCode, directory: "/accounts/claudeCode/\(name)",
                label: name, createdAt: Date(timeIntervalSince1970: 1_000)
            ))
        }
    }

    func refuse(_ sentence: String?) { refusal = sentence }

    func start(_ order: AgentWorkspaceOrder, in project: Repo) async -> AgentWorkspaceLaunch.Outcome {
        if let refusal { return .refused(.failed(refusal)) }
        started.append(order)
        do {
            let workspace = try await store.upsert(Workspace(
                repoID: project.id, name: order.name ?? "task", branch: "queue/\(started.count)",
                path: TestScratch.unique("queued"), baseBranch: order.baseBranch ?? "main"
            ))
            let chat = try await store.upsert(Session(
                workspaceID: workspace.id, title: "Task", model: order.model ?? model,
                agentKind: order.agent ?? agent, permissionMode: order.permissionMode ?? .acceptEdits
            ))
            if let account { try await store.update(sessionID: chat.id, accountID: account) }
            try await store.appendNext(sessionID: chat.id, kind: .user, payload: OrchestrationRows.owner(order.prompt))
            return .started(StartedWorkspaceSummary(
                workspaceID: workspace.id, name: workspace.name, branch: workspace.branch, path: workspace.path
            ))
        } catch {
            return .refused(.failed(error.readableMessage))
        }
    }

    func wake(_ chat: SessionID) async { woken.append(chat) }

    func stop(_ chat: SessionID) async { stopped.append(chat) }

    func verify(_ command: String, in workspace: Workspace, timeout: Int) async -> WorkspaceRunOutcome {
        verified.append(command)
        let status = outcomes.isEmpty ? 0 : outcomes.removeFirst()
        return WorkspaceRunOutcome(
            command: command, ending: .exited(status), seconds: 1.5,
            output: status == 0 ? "All tests passed" : "Test Suite failed\nexpected 3, got 4"
        )
    }

    func beginReview(_ order: ReviewOrder) async -> Result<ReviewLoopID, ReviewRefusal> {
        reviewOrders.append(order)
        let record = ReviewLoopRecord(
            coordinator: ReviewParty(), worker: ReviewParty(workspaceID: order.worker.id), reviewer: ReviewParty(),
            reviewerRequest: order.reviewer,
            brief: ReviewBrief(
                workerName: order.worker.name, workerID: order.worker.id, workerBranch: order.worker.branch,
                workerBase: order.worker.baseBranch, workerPath: order.worker.path, workerAgent: "Claude Code", task: "t"
            ),
            loop: ReviewLoop(rounds: order.rounds ?? 3)
        )
        reviews[record.id] = record
        return .success(record.id)
    }

    func finishReview(clean: Bool) {
        for (id, var record) in reviews {
            _ = record.loop.handle(.reviewRequested)
            _ = record.loop.handle(.reviewerReplied(clean ? .clean : .findings([
                ReviewFinding(file: "a.swift", line: 1, severity: .major, title: "Wrong"),
            ])))
            if !clean { _ = record.loop.handle(.cancelled) }
            reviews[id] = record
        }
    }

    func review(_ id: ReviewLoopID) async -> ReviewLoopRecord? { reviews[id] }

    func stopReview(_ id: ReviewLoopID) async { stoppedReviews.append(id) }

    func openPullRequest(in workspace: Workspace, title: String, body: String) async -> Result<String, QueueRefusal> {
        opened.append((title, body))
        return .success("https://gitlab.com/o/r/-/merge_requests/7")
    }

    func notify(_ notice: QueueNotice) async { notices.append(notice) }
}

struct QueueRig {
    let store: Store
    let repo: Repo
    let effects: FakeQueueEffects
    let clock: QueueClock
    let runner: QueueRunner

    static func make(_ label: String, settings: QueueSettings = QueueSettings()) async throws -> QueueRig {
        let store = try makeTestStore(label)
        let repo = try await store.upsert(Repo(name: "ember", path: TestScratch.unique("ember"), defaultBranch: "main"))
        try await QueueStore.save(TaskQueue(settings: settings), to: store)
        let effects = FakeQueueEffects(store: store)
        let clock = QueueClock()
        return QueueRig(
            store: store, repo: repo, effects: effects, clock: clock,
            runner: QueueRunner(store: store, effects: effects, clock: clock.reading)
        )
    }

    func restarted() -> QueueRig {
        QueueRig(store: store, repo: repo, effects: effects, clock: clock, runner: QueueRunner(store: store, effects: effects, clock: clock.reading))
    }

    @discardableResult
    func add(_ name: String, verify: String? = "make test", retries: Int = 0, after: [QueuedTask] = [], review: Bool = false, pr: Bool = false, launch: QueuedLaunch = QueuedLaunch()) async throws -> QueuedTask {
        let task = QueuedTask(
            projectID: repo.id, prompt: name, launch: launch, dependsOn: after.map(\.id),
            verification: verify.map { QueuedVerification(command: $0) }, maxRetries: retries,
            review: review ? QueuedReview(reviewer: ReviewerRequest(agent: .codex, model: "gpt-5.5")) : nil,
            openPullRequest: pr
        )
        guard case .success(let added) = await runner.add(task) else {
            throw QueueRefusal("not added")
        }
        await runner.settle()
        return added
    }

    func tick() async {
        await runner.advance()
        await runner.settle()
        await runner.advance()
        await runner.settle()
    }

    func state(_ task: QueuedTask) async -> QueuedTaskState? {
        await runner.snapshot().queue.task(task.id)?.state
    }

    func result(_ task: QueuedTask) async -> QueuedTaskResult? {
        await runner.snapshot().results[task.id]
    }

    func chat(_ task: QueuedTask) async throws -> SessionID {
        try #require(await result(task)?.sessionID)
    }

    func finishTurn(_ task: QueuedTask, replying text: String = "Done.") async throws {
        try await OrchestrationRows.turn(store, in: try await chat(task), replying: text)
        await tick()
    }

    static func limitRow() -> Data {
        Data(JSONValue.object([
            "type": .string("assistant"),
            "message": .object([
                "model": .string("<synthetic>"),
                "content": .array([.object(["type": .string("text"), "text": .string("You've hit your limit")])]),
            ]),
            "error": .string("rate_limit"),
            "api_error": .string("usage_limit_reached"),
        ]).compactJSON.utf8)
    }

    func limitTurn(_ task: QueuedTask) async throws {
        let chat = try await chat(task)
        try await store.appendNext(sessionID: chat, kind: .assistantText, payload: Self.limitRow())
        try await store.appendNext(sessionID: chat, kind: .result, payload: OrchestrationRows.result(subtype: "error", isError: true, summary: "limit"))
        await tick()
    }
}
