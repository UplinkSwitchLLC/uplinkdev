import Foundation
import Testing
@testable import Core

@Suite("Reading a GitLab workspace's merge request and jobs through glab")
struct GitLabReadingTests {
    private actor Calls {
        var seen: [[String]] = []
        func record(_ arguments: [String]) { seen.append(arguments) }
    }

    private func workspace() -> Workspace {
        Workspace(
            repoID: Repo(name: "app", path: "/nowhere/app").id,
            name: "rate card", branch: "design/rate-card", path: TestScratch.unique("gitlab-worktree"),
            baseBranch: "main", createdAt: .distantPast
        )
    }

    private func reading(
        remote: String = "git@gitlab.com:group/sub/app.git",
        _ answer: @escaping @Sendable ([String]) -> ShellResult, calls: Calls
    ) async -> PullRequestReading {
        await Forge.$remoteOverride.withValue({ _ in remote }) {
            await GitLab.$commandOverride.withValue({ arguments, _ in
                await calls.record(arguments)
                return answer(arguments)
            }) {
                await GitLab.readPullRequestAndChecks(for: workspace(), maxAge: .zero)
            }
        }
    }

    private static func ok(_ text: String) -> ShellResult { ShellResult(status: 0, stdout: text, stderr: "") }

    @Test("the branch's merge request, then its detail, then its head pipeline's jobs")
    func readsMergeRequestAndJobs() async throws {
        let calls = Calls()
        let pipeline = #"{"id": 3126058856, "status": "failed", "web_url": "https://gitlab.com/group/sub/app/-/pipelines/3126058856"}"#
        let read = await reading({ arguments in
            let path = arguments[3]
            if path.contains("/merge_requests?") { return Self.ok("[\(GitLabFixtures.mergeRequest())]") }
            if path.hasSuffix("/merge_requests/750") {
                return Self.ok(GitLabFixtures.mergeRequest(draft: false, status: "ci_must_pass", pipeline: pipeline))
            }
            return Self.ok("[\(GitLabFixtures.ranJob), \(GitLabFixtures.job("lint", "success", stage: "test", id: 2))]")
        }, calls: calls)

        guard case .current(let found) = read.pullRequest else {
            Issue.record("expected a merge request, got \(read.pullRequest)")
            return
        }
        let pullRequest = try #require(found)
        #expect(pullRequest.number == 750)
        #expect(pullRequest.checks == .failing)
        #expect(pullRequest.checksSummary == "1 of 2 jobs failed")
        #expect(read.checks?.runs.map(\.name) == ["workload", "lint"])

        let seen = await calls.seen
        #expect(seen.count == 3)
        #expect(seen.allSatisfy { $0.prefix(3) == ["api", "--hostname", "gitlab.com"] })
        #expect(seen[0][3] == "projects/group%2Fsub%2Fapp/merge_requests?source_branch=design%2Frate-card"
            + "&state=all&order_by=updated_at&sort=desc&per_page=50")
        #expect(seen[1][3] == "projects/group%2Fsub%2Fapp/merge_requests/750")
        #expect(seen[2][3] == "projects/group%2Fsub%2Fapp/pipelines/3126058856/jobs?per_page=100")
    }

    @Test("no pipeline yet is no jobs, not an unreadable list")
    func noPipeline() async throws {
        let calls = Calls()
        let read = await reading({ arguments in
            arguments[3].contains("?") ? Self.ok("[\(GitLabFixtures.mergeRequest())]") : Self.ok(GitLabFixtures.mergeRequest())
        }, calls: calls)
        guard case .current(let found) = read.pullRequest else {
            Issue.record("expected a merge request")
            return
        }
        #expect(try #require(found).checks == PullRequest.Checks.none)
        #expect(await calls.seen.count == 2)
    }

    @Test("a branch with no merge request reads as none")
    func noMergeRequest() async {
        let calls = Calls()
        let read = await reading({ _ in Self.ok("[]") }, calls: calls)
        guard case .current(let found) = read.pullRequest else {
            Issue.record("expected no merge request, got \(read.pullRequest)")
            return
        }
        #expect(found == nil)
    }

    @Test("a 401 from GitLab reads as signed out, named for GitLab")
    func signedOut() async {
        let calls = Calls()
        let read = await reading({ _ in
            ShellResult(status: 1, stdout: #"{"message":"401 Unauthorized"}"#, stderr: "glab: 401 Unauthorized (HTTP 401)")
        }, calls: calls)
        guard case .unavailable(let failure) = read.pullRequest else {
            Issue.record("expected a failure")
            return
        }
        #expect(failure.reason == .authentication)
        #expect(failure.message == GitLab.signedOutMessage)
        #expect(failure.forge == .gitLab)
        #expect(failure.headline(hasPullRequest: false) == "GitLab could not refresh")
    }

    @Test("jobs GitLab will not show leave the merge request with its checks unreadable")
    func jobsRefused() async throws {
        let calls = Calls()
        let pipeline = #"{"id": 9, "status": "running"}"#
        let read = await reading({ arguments in
            if arguments[3].contains("/merge_requests?") { return Self.ok("[\(GitLabFixtures.mergeRequest())]") }
            if arguments[3].hasSuffix("/merge_requests/750") { return Self.ok(GitLabFixtures.mergeRequest(pipeline: pipeline)) }
            return ShellResult(status: 1, stdout: "", stderr: "glab: 403 Forbidden (HTTP 403)")
        }, calls: calls)
        guard case .current(let found) = read.pullRequest else {
            Issue.record("expected a merge request")
            return
        }
        #expect(try #require(found).checks == .unavailable)
        #expect(read.checks == nil || read.checks?.runs.isEmpty == true)
    }

    @Test("glab auth status names every host glab is signed in to, and none it failed to reach")
    func authStatus() {
        #expect(GitLabAuthStatus.decode(GitLabFixtures.signedIn)?.accounts
            == [GitLabAccount(host: "gitlab.com", user: "owner", tokenSource: "keyring")])
        #expect(GitLabAuthStatus.decode(GitLabFixtures.signedOut)?.accounts == [])
        #expect(SetupProbe.gitLabOutcome(status: Self.ok(GitLabFixtures.signedIn)) == .ready(detail: "owner on gitlab.com"))
        #expect(SetupProbe.gitLabOutcome(status: ShellResult(status: 1, stdout: GitLabFixtures.signedOut, stderr: ""))
            == .needsSignIn(detail: nil))
        #expect(SetupProbe.gitLabOutcome(status: nil) == .needsSignIn(detail: nil))
        #expect(GitHostingWording.gitLabAccounts([GitLabAccount(host: "gitlab.com", user: "owner", tokenSource: nil)])
            == "owner on gitlab.com")
    }

    @Test("access is ready only when glab is signed in to the repository's own host")
    func access() async {
        func access(_ status: String, remote: String) async -> GitHubAccess {
            await Forge.$remoteOverride.withValue({ _ in remote }) {
                await GitLab.$commandOverride.withValue({ _, _ in Self.ok(status) }) {
                    await GitLab.access(directory: TestScratch.unique("gitlab-access"))
                }
            }
        }
        #expect(await access(GitLabFixtures.signedIn, remote: "git@gitlab.com:group/app.git") == .ready)
        #expect(await access(GitLabFixtures.signedIn, remote: "git@gitlab.acme.internal:group/app.git") == .signedOut)
        #expect(await access(GitLabFixtures.signedOut, remote: "git@gitlab.com:group/app.git") == .signedOut)
    }
}
