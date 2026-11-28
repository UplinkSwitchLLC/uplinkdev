import Foundation

struct GitLabMergeRequestPayload: Decodable, Sendable {
    struct Pipeline: Decodable, Sendable {
        let id: Int?
        let status: String?
        let webURL: String?

        enum CodingKeys: String, CodingKey {
            case id, status
            case webURL = "web_url"
        }
    }

    struct User: Decodable, Sendable {
        let id: Int?
        let username: String?
    }

    let iid: Int?
    let title: String?
    let state: String?
    let draft: Bool?
    let webURL: String?
    let sourceBranch: String?
    let targetBranch: String?
    let sourceProjectID: Int?
    let targetProjectID: Int?
    let sha: String?
    let detailedMergeStatus: String?
    let hasConflicts: Bool?
    let updatedAt: String?
    let mergedAt: String?
    let closedAt: String?
    let author: User?
    let headPipeline: Pipeline?

    enum CodingKeys: String, CodingKey {
        case iid, title, state, draft, sha, author
        case webURL = "web_url"
        case sourceBranch = "source_branch"
        case targetBranch = "target_branch"
        case sourceProjectID = "source_project_id"
        case targetProjectID = "target_project_id"
        case detailedMergeStatus = "detailed_merge_status"
        case hasConflicts = "has_conflicts"
        case updatedAt = "updated_at"
        case mergedAt = "merged_at"
        case closedAt = "closed_at"
        case headPipeline = "head_pipeline"
    }

    var unifiedState: String {
        switch state?.lowercased() {
        case "opened", "locked": "OPEN"
        case "merged": "MERGED"
        case "closed": "CLOSED"
        default: "UNKNOWN"
        }
    }

    var isFromFork: Bool? {
        guard let sourceProjectID, let targetProjectID else { return nil }
        return sourceProjectID != targetProjectID
    }

    var mergeable: String? {
        if hasConflicts == true { return "CONFLICTING" }
        switch detailedMergeStatus?.lowercased() {
        case nil: return nil
        case "conflict": return "CONFLICTING"
        case "mergeable": return "MERGEABLE"
        case "unchecked", "checking", "approvals_syncing", "preparing": return "UNKNOWN"
        case "need_rebase": return "BEHIND"
        default: return "BLOCKED"
        }
    }

    var reviewDecision: String? {
        switch detailedMergeStatus?.lowercased() {
        case "not_approved": "REVIEW_REQUIRED"
        case "requested_changes": "CHANGES_REQUESTED"
        default: nil
        }
    }

    var closedDate: Date? {
        switch unifiedState {
        case "MERGED": BitbucketDates.parse(mergedAt ?? updatedAt)
        case "CLOSED": BitbucketDates.parse(closedAt ?? updatedAt)
        default: nil
        }
    }

    func pullRequest(runs read: [CheckRun]?) -> PullRequest {
        let runs = read ?? []
        let (checks, summary) = read.map(GitLab.rollup) ?? (.unavailable, GitHub.checksUnavailableSummary)
        return PullRequest(
            number: iid ?? 0,
            title: title ?? "",
            url: webURL ?? "",
            state: unifiedState,
            isDraft: draft ?? false,
            mergeable: unifiedState == "OPEN" ? mergeable : nil,
            checks: checks,
            checksSummary: summary,
            reviewDecision: reviewDecision,
            branch: sourceBranch ?? "",
            baseBranch: targetBranch ?? "",
            closedAt: closedDate,
            headCommit: sha,
            author: author?.id.map(String.init),
            isFromFork: isFromFork,
            hasUnfinishedChecks: read.map { _ in runs.contains { [.running, .queued].contains(CheckState($0)) } },
            hasFixableCheckFailure: read.map { _ in runs.contains { CheckState($0) == .failed && $0.isRequired } }
        )
    }

    var listing: PullRequestListing {
        PullRequestListing(
            number: iid ?? 0,
            title: title ?? "",
            author: author?.username ?? "",
            headRefName: sourceBranch ?? "",
            baseRefName: targetBranch ?? "",
            isDraft: draft ?? false,
            state: unifiedState,
            isCrossRepository: isFromFork ?? true,
            headRepositoryOwner: nil
        )
    }
}

struct GitLabJobPayload: Decodable, Sendable {
    let id: Int?
    let name: String?
    let stage: String?
    let status: String?
    let allowFailure: Bool?
    let webURL: String?
    let startedAt: String?
    let finishedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, stage, status
        case allowFailure = "allow_failure"
        case webURL = "web_url"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
    }

    var checkRun: CheckRun {
        let mapped: (status: String, conclusion: String?) = switch status?.lowercased() {
        case "success": ("COMPLETED", "SUCCESS")
        case "failed": ("COMPLETED", "FAILURE")
        case "canceled", "canceling": ("COMPLETED", "CANCELLED")
        case "skipped": ("COMPLETED", "SKIPPED")
        case "manual": ("COMPLETED", "NEUTRAL")
        case "running": ("IN_PROGRESS", nil)
        default: ("QUEUED", nil)
        }
        return CheckRun(
            name: name ?? "Job",
            status: mapped.status,
            conclusion: mapped.conclusion,
            detailsURL: webURL,
            startedAt: BitbucketDates.parse(startedAt),
            completedAt: mapped.status == "COMPLETED" ? BitbucketDates.parse(finishedAt) : nil,
            workflowName: stage,
            isRequired: !(allowFailure ?? false)
        )
    }
}
