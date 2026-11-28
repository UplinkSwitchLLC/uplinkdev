import Foundation
import Testing
@testable import Core

@Suite("A GitLab merge request and its pipeline's jobs, as the bar reads them")
struct GitLabMergeRequestTests {
    private func decode(_ json: String) throws -> GitLabMergeRequestPayload {
        try GitLab.decode(GitLabMergeRequestPayload.self, from: json)
    }

    private func jobs(_ json: String...) throws -> [CheckRun] {
        try GitLab.decode([GitLabJobPayload].self, from: "[" + json.joined(separator: ",") + "]").map(\.checkRun)
    }

    @Test("the fields glab api answers with land where the bar reads them")
    func mapsMergeRequest() throws {
        let payload = try decode(GitLabFixtures.mergedWithPipeline)
        let pullRequest = payload.pullRequest(runs: try jobs(GitLabFixtures.quotaJob))

        #expect(pullRequest.number == 24)
        #expect(pullRequest.title == "docs: add the readme images")
        #expect(pullRequest.url == "https://gitlab.com/group/sub/app/-/merge_requests/24")
        #expect(pullRequest.state == "MERGED")
        #expect(pullRequest.isDraft == false)
        #expect(pullRequest.branch == "docs/readme-images")
        #expect(pullRequest.baseBranch == "main")
        #expect(pullRequest.headCommit == "ec0877b9cfc74cb2f77b8ddadf4326198bcfda7e")
        #expect(pullRequest.author == "1001")
        #expect(pullRequest.isFromFork == false)
        #expect(pullRequest.closedAt != nil)
        #expect(pullRequest.mergeable == nil)
        #expect(pullRequest.checks == .failing)
        #expect(pullRequest.checksSummary == "1 of 1 job failed")
        #expect(payload.headPipeline?.id == 3126058856)
    }

    @Test(
        "GitLab's states become the three the bar knows",
        arguments: [("opened", "OPEN"), ("locked", "OPEN"), ("merged", "MERGED"), ("closed", "CLOSED"), ("weird", "UNKNOWN")]
    )
    func mapsState(gitLab: String, unified: String) throws {
        #expect(try decode(GitLabFixtures.mergeRequest(state: gitLab)).unifiedState == unified)
    }

    @Test("an unknown state holds the merge, worded for GitLab")
    func unknownStateHeld() throws {
        let pullRequest = try decode(GitLabFixtures.mergeRequest(state: "weird", draft: false, status: "mergeable"))
            .pullRequest(runs: [])
        #expect(pullRequest.status.canMerge == false)
        #expect(pullRequest.status.blockedReason == "GitLab reports a state UplinkDev does not know for this merge request.")
    }

    @Test(
        "detailed_merge_status and has_conflicts become the mergeability the bar reads",
        arguments: [
            ("mergeable", false, "MERGEABLE"), ("conflict", false, "CONFLICTING"), ("mergeable", true, "CONFLICTING"),
            ("unchecked", false, "UNKNOWN"), ("checking", false, "UNKNOWN"), ("need_rebase", false, "BEHIND"),
            ("not_approved", false, "BLOCKED"), ("ci_must_pass", false, "BLOCKED"),
        ]
    )
    func mergeability(status: String, conflicts: Bool, expected: String) throws {
        let pullRequest = try decode(GitLabFixtures.mergeRequest(draft: false, status: status, conflicts: conflicts))
            .pullRequest(runs: [])
        #expect(pullRequest.mergeable == expected)
        #expect(pullRequest.hasConflicts == (expected == "CONFLICTING"))
        #expect(pullRequest.isMergeabilityUnknown == (expected == "UNKNOWN"))
    }

    @Test("an approval GitLab still waits for, and changes asked for, reach the review line")
    func review() throws {
        #expect(try decode(GitLabFixtures.mergeRequest(status: "not_approved")).reviewDecision == "REVIEW_REQUIRED")
        #expect(try decode(GitLabFixtures.mergeRequest(status: "requested_changes")).reviewDecision == "CHANGES_REQUESTED")
        #expect(try decode(GitLabFixtures.mergeRequest(status: "mergeable")).reviewDecision == nil)
    }

    @Test("an open draft with a conflict reads as a conflict first, and a clean open one can merge")
    func standing() throws {
        let conflicted = try decode(GitLabFixtures.mergeRequest(draft: true, conflicts: true)).pullRequest(runs: [])
        #expect(conflicted.status.remedy == .fixConflicts)
        let ready = try decode(GitLabFixtures.mergeRequest(draft: false, status: "mergeable")).pullRequest(runs: [])
        #expect(ready.status.canMerge)
        #expect(ready.status.text == "Ready to merge")
    }

    @Test("a merge request from another project is a fork, and only one from this project is chosen")
    func forks() throws {
        let fork = try decode(GitLabFixtures.mergeRequest(source: 1, target: 2))
        let own = try decode(GitLabFixtures.mergeRequest(iid: 751, state: "merged"))
        #expect(fork.isFromFork == true)
        #expect(fork.listing.isCrossRepository)
        #expect(GitLab.choose([fork], createdAt: .distantPast) == nil)
        #expect(GitLab.choose([fork, own], createdAt: .distantPast)?.iid == 751)
    }

    @Test("an open merge request wins, and a closed one counts only if it closed after the workspace was made")
    func choosing() throws {
        let merged = try decode(GitLabFixtures.mergeRequest(iid: 1, state: "merged", updatedAt: "2026-11-01T00:00:00Z"))
        let open = try decode(GitLabFixtures.mergeRequest(iid: 2))
        let created = try #require(BitbucketDates.parse("2026-11-10T00:00:00Z"))
        #expect(GitLab.choose([merged, open], createdAt: created)?.iid == 2)
        #expect(GitLab.choose([merged], createdAt: created) == nil)
        #expect(GitLab.choose([merged], createdAt: .distantPast)?.iid == 1)
    }

    @Test("the picker's listing carries the source branch, the target and the draft flag")
    func listing() throws {
        let listing = try decode(GitLabFixtures.mergeRequest()).listing
        #expect(listing.number == 750)
        #expect(listing.headRefName == "design/rate-card")
        #expect(listing.baseRefName == "main")
        #expect(listing.isDraft)
        #expect(listing.author == "owner")
        #expect(listing.isOpen)
        #expect(!listing.isCrossRepository)
    }

    @Test("a real job becomes a check run with its stage, its link and its duration")
    func ranJob() throws {
        let run = try #require(try jobs(GitLabFixtures.ranJob).first)
        #expect(run.name == "workload")
        #expect(run.workflowName == "build")
        #expect(run.detailsURL == "https://gitlab.com/group/sub/app/-/jobs/18316032272")
        #expect(CheckState(run) == .failed)
        #expect(run.isRequired)
        let started = try #require(run.startedAt)
        let finished = try #require(run.completedAt)
        #expect(abs(finished.timeIntervalSince(started) - 55.263) < 0.01)
    }

    @Test(
        "every job status GitLab documents lands on one of the app's check states",
        arguments: [
            ("success", CheckState.passed), ("failed", .failed), ("canceled", .failed), ("canceling", .failed),
            ("skipped", .skipped), ("manual", .neutral), ("running", .running), ("pending", .queued),
            ("created", .queued), ("preparing", .queued), ("waiting_for_resource", .queued), ("scheduled", .queued),
        ]
    )
    func jobStates(status: String, state: CheckState) throws {
        let run = try #require(try jobs(GitLabFixtures.job("lint", status)).first)
        #expect(CheckState(run) == state)
    }

    @Test("the summary counts jobs, and a job allowed to fail does not fail the merge request")
    func summary() throws {
        let passing = try jobs(
            GitLabFixtures.job("lint", "success", id: 1), GitLabFixtures.job("unit", "success", id: 2),
            GitLabFixtures.job("e2e", "failed", allowFailure: true, id: 3)
        )
        #expect(GitLab.rollup(passing) == (.passing, "2 of 3 jobs passed"))

        let running = try jobs(GitLabFixtures.job("lint", "success", id: 1), GitLabFixtures.job("unit", "running", id: 2))
        #expect(GitLab.rollup(running) == (.pending, "1 of 2 jobs passed, 1 running"))

        let queued = try jobs(GitLabFixtures.job("lint", "pending", id: 1))
        #expect(GitLab.rollup(queued) == (.pending, "0 of 1 job passed, 1 queued"))

        let failing = try jobs(
            GitLabFixtures.job("lint", "failed", id: 1), GitLabFixtures.job("unit", "success", id: 2),
            GitLabFixtures.job("e2e", "success", id: 3), GitLabFixtures.job("docs", "success", id: 4),
            GitLabFixtures.job("pack", "success", id: 5)
        )
        #expect(GitLab.rollup(failing) == (.failing, "1 of 5 jobs failed"))
        #expect(GitLab.rollup([]) == (PullRequest.Checks.none, "No jobs"))
    }

    @Test("a failed job that may fail is not offered to the agent to fix")
    func optionalFailureIsNotFixable() throws {
        let payload = try decode(GitLabFixtures.mergeRequest(draft: false, status: "mergeable"))
        let optional = payload.pullRequest(runs: try jobs(GitLabFixtures.job("e2e", "failed", allowFailure: true)))
        #expect(optional.hasFixableCheckFailure == false)
        let required = payload.pullRequest(runs: try jobs(GitLabFixtures.job("e2e", "failed")))
        #expect(required.hasFixableCheckFailure == true)
        #expect(payload.pullRequest(runs: nil).checks == .unavailable)
    }
}
