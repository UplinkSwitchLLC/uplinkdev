import Foundation

public struct QueuedLaunch: Sendable, Hashable, Codable {
    public var preset: String?
    public var agent: AgentKind?
    public var model: String?
    public var effort: String?
    public var permissionMode: PermissionMode?

    public init(
        preset: String? = nil, agent: AgentKind? = nil, model: String? = nil, effort: String? = nil,
        permissionMode: PermissionMode? = nil
    ) {
        self.preset = preset
        self.agent = agent
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
    }

    public var explicit: WorkspaceStartChoice {
        WorkspaceStartChoice(agent: agent, model: model, effort: effort, permissionMode: permissionMode)
    }

    public func resolved(in presets: ModelPresetList) -> Result<WorkspaceStartChoice, WorkspaceStartPresetTrouble> {
        guard let preset else { return .success(explicit) }
        return WorkspaceStartPreset.find(preset, in: presets).map { WorkspaceStartPreset.apply($0, to: explicit) }
    }
}

public struct QueuedVerification: Sendable, Hashable, Codable {
    public var command: String
    public var timeoutSeconds: Int

    public init(command: String, timeoutSeconds: Int = WorkspaceRun.defaultTimeout) {
        self.command = command
        self.timeoutSeconds = WorkspaceRun.timeout(timeoutSeconds)
    }
}

public struct QueuedReview: Sendable, Hashable, Codable {
    public var reviewer: ReviewerRequest
    public var maxRounds: Int?

    public init(reviewer: ReviewerRequest, maxRounds: Int? = nil) {
        self.reviewer = reviewer
        self.maxRounds = maxRounds.map(ReviewLoop.cap)
    }
}

public struct QueuedTask: Sendable, Hashable, Codable, Identifiable {
    public static let maximumRetries = 5

    public var id: QueuedTaskID
    public var projectID: RepoID
    public var prompt: String
    public var launch: QueuedLaunch
    public var baseBranch: String?
    public var dependsOn: [QueuedTaskID]
    public var verification: QueuedVerification?
    public var maxRetries: Int
    public var review: QueuedReview?
    public var openPullRequest: Bool
    public var addedBy: WorkspaceID?
    public var permissionCeiling: PermissionMode?
    public var automation: AutomationID?
    public internal(set) var state: QueuedTaskState
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: QueuedTaskID = .new(),
        projectID: RepoID,
        prompt: String,
        launch: QueuedLaunch = QueuedLaunch(),
        baseBranch: String? = nil,
        dependsOn: [QueuedTaskID] = [],
        verification: QueuedVerification? = nil,
        maxRetries: Int = 0,
        review: QueuedReview? = nil,
        openPullRequest: Bool = false,
        addedBy: WorkspaceID? = nil,
        permissionCeiling: PermissionMode? = nil,
        automation: AutomationID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.prompt = prompt
        self.launch = launch
        self.baseBranch = baseBranch
        self.dependsOn = dependsOn
        self.verification = verification
        self.maxRetries = Self.cap(retries: maxRetries)
        self.review = review
        self.openPullRequest = openPullRequest
        self.addedBy = addedBy
        self.permissionCeiling = permissionCeiling
        self.automation = automation
        self.state = .queued
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    public static func cap(retries: Int) -> Int {
        min(max(retries, 0), maximumRetries)
    }

    public var title: String { Self.title(of: prompt) }

    public static func title(of prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 72 ? String(trimmed.prefix(71)) + "…" : trimmed
    }

    public func cappedMode(_ mode: PermissionMode?, on agent: AgentKind) -> PermissionMode? {
        guard let ceiling = permissionCeiling else { return mode }
        guard let mode else { return ceiling }
        let authority = ChildPermissionCeiling.Authority.chat(ceiling)
        return ChildPermissionCeiling.allows(mode, on: agent, under: authority) ? mode : ceiling
    }

    @discardableResult
    public mutating func apply(_ event: QueuedTaskEvent, at date: Date = Date()) -> StateTransition<QueuedTaskState> {
        let outcome = state.transition(on: event)
        if let next = outcome.destination {
            state = next
            updatedAt = date
        }
        return outcome
    }
}
