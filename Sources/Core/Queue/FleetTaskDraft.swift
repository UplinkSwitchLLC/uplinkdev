import Foundation

public struct FleetTaskDraft: Sendable, Equatable {
    public var projectID: RepoID?
    public var preset: String = ""
    public var prompt: String = ""
    public var baseBranch: String = ""
    public var dependsOn: Set<QueuedTaskID> = []
    public var verifyCommand: String = ""
    public var verifyTimeout: Int = WorkspaceRun.defaultTimeout
    public var retries: Int = 0
    public var reviews: Bool = false
    public var reviewerPreset: String = ""
    public var reviewRounds: Int = ReviewLoop.defaultRounds
    public var opensPullRequest: Bool = false

    public init(projectID: RepoID? = nil) {
        self.projectID = projectID
    }

    public static let noPreset = "Project default"

    public func task(order: [QueuedTaskID], now: Date = Date()) -> Result<QueuedTask, QueueRefusal> {
        guard let projectID else { return .failure(QueueRefusal("Choose the project the task runs in.")) }
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return .failure(QueueRefusal("Write the prompt the agent starts with.")) }
        let command = verifyCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let reviewer = reviewerPreset.trimmingCharacters(in: .whitespacesAndNewlines)
        if reviews, reviewer.isEmpty {
            return .failure(QueueRefusal("Choose a preset for the reviewer, on another model than the task's."))
        }
        let branch = baseBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = preset.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(QueuedTask(
            projectID: projectID,
            prompt: prompt,
            launch: QueuedLaunch(preset: preset.isEmpty ? nil : preset),
            baseBranch: branch.isEmpty ? nil : branch,
            dependsOn: order.filter(dependsOn.contains),
            verification: command.isEmpty ? nil : QueuedVerification(command: command, timeoutSeconds: verifyTimeout),
            maxRetries: command.isEmpty ? 0 : retries,
            review: reviews ? QueuedReview(reviewer: ReviewerRequest(preset: reviewer), maxRounds: reviewRounds) : nil,
            openPullRequest: opensPullRequest,
            createdAt: now
        ))
    }
}
