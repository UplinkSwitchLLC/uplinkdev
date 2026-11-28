import Foundation

public extension GitLab {
    static let mergeRequestsListed = 30

    internal static func openMergeRequestsArguments(in repository: ForgeRepository) -> [String] {
        api(
            "\(projectPath(of: repository))/merge_requests?state=opened&order_by=updated_at&sort=desc"
                + "&per_page=\(mergeRequestsListed)",
            in: repository
        )
    }

    static func openPullRequests(repoPath: String) async throws -> [PullRequestListing] {
        let repository = try await connection(in: repoPath)
        let output = try await checked(openMergeRequestsArguments(in: repository), directory: repoPath)
        return WorkspaceCheckoutPlan.offered(try decode([GitLabMergeRequestPayload].self, from: output).map(\.listing))
    }

    static func pullRequestSummary(number: Int, repoPath: String) async throws -> PullRequestListing {
        guard number > 0 else { throw GitHubError("\(number) is not a merge request number") }
        let repository = try await connection(in: repoPath)
        guard let found = try await mergeRequest(number: number, in: repository, directory: repoPath) else {
            throw GitHubError("Could not read merge request !\(number): GitLab has no such merge request.")
        }
        return found.listing
    }

    internal static func serverReference(number: Int, remote: String) -> String {
        "refs/remotes/\(remote)/merge-requests/\(number)"
    }

    internal static func fetchArguments(number: Int, remote: String) -> [String] {
        ["fetch", remote, "+refs/merge-requests/\(number)/head:\(serverReference(number: number, remote: remote))"]
    }

    internal static func checkoutRefusal(for request: PullRequestListing, localBranch: String) -> String? {
        guard request.number > 0 else { return "\(request.number) is not a merge request number" }
        guard Git.isValidBranchName(localBranch) else { return "'\(localBranch)' is not a valid branch name" }
        return nil
    }

    internal static func checkoutSteps(
        route: BitbucketCheckoutRoute?, localBranch: String, server: String
    ) -> [[String]] {
        switch route {
        case nil: [["checkout", "-b", localBranch, server, "--"]]
        case .keepLocal: [["checkout", localBranch, "--"]]
        case .fastForward: [["checkout", localBranch, "--"], ["merge", "--ff-only", server]]
        case .bkt, .diverged: []
        }
    }

    static func checkoutPullRequest(_ request: PullRequestListing, into worktree: String, localBranch: String) async throws {
        if let refusal = checkoutRefusal(for: request, localBranch: localBranch) { throw GitHubError(refusal) }
        let base = try? await Git.repositoryContext(in: worktree).baseRemote
        let remote = BitbucketLocalCheckout.remote(named: base)
        let fetch = fetchArguments(number: request.number, remote: remote)
        let fetched = try await Git.runAgainstRemote(fetch, in: worktree, timeout: .seconds(120))
        guard fetched.ok else { throw refusal(request, fetched) }
        let server = serverReference(number: request.number, remote: remote)
        let local = "refs/heads/\(localBranch)"
        var route: BitbucketCheckoutRoute?
        if try await Git.run(["rev-parse", "--verify", "--quiet", local], in: worktree).ok {
            route = BitbucketCheckoutRoute.choose(
                localHasServer: await Git.isAncestor(server, of: local, in: worktree),
                serverHasLocal: await Git.isAncestor(local, of: server, in: worktree)
            )
        }
        if route == .diverged {
            throw GitHubError(
                "Could not check out merge request !\(request.number): the local branch '\(localBranch)' does not contain "
                    + "it as GitLab has it, and is not behind it either. Nothing was changed; rebase or rename the local "
                    + "branch, then try again."
            )
        }
        for step in checkoutSteps(route: route, localBranch: localBranch, server: server) {
            let result = try await Git.run(step, in: worktree)
            guard result.ok else { throw refusal(request, result) }
        }
        for setting in Bitbucket.trackingConfiguration(for: request, localBranch: localBranch, remote: remote) {
            _ = try? await Git.run(setting, in: worktree)
        }
    }

    private static func refusal(_ request: PullRequestListing, _ result: ShellResult) -> GitHubError {
        GitHubError(
            "Could not check out merge request !\(request.number): "
                + (result.stderr.isEmpty ? result.stdout : result.stderr)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .suffix(400)
        )
    }
}
