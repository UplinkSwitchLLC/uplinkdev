import Foundation

public struct QueueNotice: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case succeeded
        case failed
        case needsOwner
        case halted
    }

    public var kind: Kind
    public var task: QueuedTaskID?
    public var workspaceID: WorkspaceID?
    public var sessionID: SessionID?
    public var title: String
    public var sentence: String

    public init(
        kind: Kind, task: QueuedTaskID? = nil, workspaceID: WorkspaceID? = nil, sessionID: SessionID? = nil,
        title: String, sentence: String
    ) {
        self.kind = kind
        self.task = task
        self.workspaceID = workspaceID
        self.sessionID = sessionID
        self.title = title
        self.sentence = sentence
    }

    public var event: NotificationEvent {
        switch kind {
        case .succeeded: .turnFinished
        case .failed, .halted: .agentFailed
        case .needsOwner: .needsInput
        }
    }
}

public protocol QueueEffects: Sendable {
    func start(_ order: AgentWorkspaceOrder, in project: Repo) async -> AgentWorkspaceLaunch.Outcome
    func wake(_ chat: SessionID) async
    func stop(_ chat: SessionID) async
    func verify(_ command: String, in workspace: Workspace, timeout: Int) async -> WorkspaceRunOutcome
    func beginReview(_ order: ReviewOrder) async -> Result<ReviewLoopID, ReviewRefusal>
    func review(_ id: ReviewLoopID) async -> ReviewLoopRecord?
    func stopReview(_ id: ReviewLoopID) async
    func openPullRequest(in workspace: Workspace, title: String, body: String) async -> Result<String, QueueRefusal>
    func notify(_ notice: QueueNotice) async
}

public struct QueueLiveEffects: QueueEffects {
    public typealias Starting = @Sendable (AgentWorkspaceOrder, Repo) async -> AgentWorkspaceLaunch.Outcome
    public typealias Waking = @Sendable (SessionID) async -> Void
    public typealias Noticing = @Sendable (QueueNotice) async -> Void

    let store: Store
    let starting: Starting
    let waking: Waking
    let stopping: Waking
    let noticing: Noticing
    let reviews: ReviewPassReaching

    public init(
        store: Store, start: @escaping Starting, wake: @escaping Waking, stop: @escaping Waking,
        notify: @escaping Noticing, reviews: @escaping ReviewPassReaching
    ) {
        self.store = store
        self.starting = start
        self.waking = wake
        self.stopping = stop
        self.noticing = notify
        self.reviews = reviews
    }

    public static func launching(_ start: @escaping WorkspaceStarting, store: Store) -> Starting {
        { order, project in
            await AgentWorkspaceLaunch(start: start).launch(order, in: project, as: .owner, origin: .user, store: store)
        }
    }

    public func start(_ order: AgentWorkspaceOrder, in project: Repo) async -> AgentWorkspaceLaunch.Outcome {
        await starting(order, project)
    }

    public func wake(_ chat: SessionID) async { await waking(chat) }

    public func stop(_ chat: SessionID) async { await stopping(chat) }

    public func verify(_ command: String, in workspace: Workspace, timeout: Int) async -> WorkspaceRunOutcome {
        guard let repo = try? await store.repo(id: workspace.repoID) else {
            return WorkspaceRunOutcome(command: command, ending: .failed("the project is gone"), seconds: 0, output: "")
        }
        let environment = WorkspaceManager(store: store).environment(for: workspace, repo: repo, port: workspace.port)
        return await WorkspaceRun.perform(command, in: workspace, environment: environment, timeout: timeout)
    }

    public func beginReview(_ order: ReviewOrder) async -> Result<ReviewLoopID, ReviewRefusal> {
        guard let pass = await reviews() else { return .failure(ReviewRefusal(ReviewToolSupport.notReady)) }
        return await pass.begin(order, as: .owner).map(\.id)
    }

    public func review(_ id: ReviewLoopID) async -> ReviewLoopRecord? {
        await reviews()?.record(id)
    }

    public func stopReview(_ id: ReviewLoopID) async {
        _ = await reviews()?.stop(id)
    }

    public func openPullRequest(in workspace: Workspace, title: String, body: String) async -> Result<String, QueueRefusal> {
        await FleetPullRequest.open(in: workspace, title: title, body: body)
    }

    public func notify(_ notice: QueueNotice) async { await noticing(notice) }
}
