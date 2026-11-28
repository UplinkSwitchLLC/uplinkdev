import Foundation

public extension GitLab {
    internal static func createArguments(
        source: String, target: String, title: String, body: String, draft: Bool, in repository: ForgeRepository
    ) -> [String] {
        [
            "mr", "create", "--source-branch", source, "--target-branch", target,
            "--title", title, "--description", body, "--yes",
            "--repo", repositoryFlag(repository),
        ] + (draft ? ["--draft"] : [])
    }

    static func createMergeRequest(
        worktree: String, base: String, title: String, body: String, draft: Bool
    ) async throws -> PullRequest {
        guard Git.isValidBranchName(base) else {
            throw GitHubError("refusing to open a merge request against '\(base)': not a valid branch name")
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw GitHubError("A merge request needs a title.") }
        let repository = try await connection(in: worktree)
        guard let source = try await Git.currentBranch(of: worktree), Git.isValidBranchName(source), source != base else {
            throw GitHubError("refusing to open a merge request into '\(base)' from this checkout's branch")
        }
        if commandOverride == nil, !(await GitHub.hasRemoteBranch(source, worktree: worktree)) {
            try await GitHub.push(worktree: worktree, branch: source, setUpstream: true, timeout: .seconds(120))
        }
        let arguments = createArguments(
            source: source, target: base, title: trimmedTitle, body: body, draft: draft, in: repository
        )
        _ = try await checked(arguments, directory: worktree, timeout: .seconds(60))
        let found = try decode(
            [GitLabMergeRequestPayload].self,
            from: try await checked(mergeRequestsArguments(branch: source, in: repository), directory: worktree)
        )
        guard let open = found.first(where: { $0.unifiedState == "OPEN" && $0.isFromFork != true }), let iid = open.iid,
              let detail = try await mergeRequest(number: iid, in: repository, directory: worktree)
        else { throw GitHubError("glab created the merge request, but GitLab did not list it for \(source).") }
        return detail.pullRequest(runs: [])
    }
}
