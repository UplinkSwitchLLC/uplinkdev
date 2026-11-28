import Foundation

public extension PromptRegistry {
    static func defaultTemplate(for id: PromptID, forge: ForgeKind) -> String {
        if forge == .bitbucket, let bitbucket = bitbucketDefaults[id] { return bitbucket }
        if forge == .gitLab, let gitLab = gitLabDefaults[id] { return gitLab }
        return definition(for: id).defaultTemplate
    }

    static let bitbucketDefaults: [PromptID: String] = [
        .markReadyForReview: """
        Mark pull request {{url}} ready for review on Bitbucket using `bkt pr ready <number>`, the \
        number being the last part of that URL, then verify with `bkt pr view <number> --json` that \
        it is no longer a draft. If Bitbucket refuses, explain why. Do not merge the pull request, \
        commit or push changes, or start any other work.
        """,
    ]

    static let gitLabDefaults: [PromptID: String] = [
        .markReadyForReview: """
        Mark merge request {{url}} ready for review on GitLab using `glab mr update <number> --ready`, \
        the number being the last part of that URL, then verify with `glab mr view <number> -F json` \
        that `draft` is false. If GitLab refuses, explain why. Do not merge the merge request, \
        commit or push changes, or start any other work.
        """,
        .createPullRequest: """
        Create a merge request on GitLab for this workspace against {{base_branch}}.
        """,
        .fixConflicts: """
        Merge request !{{number}} conflicts with {{base_branch}}, so GitLab will not merge it as it \
        stands. Resolve that here, in this worktree, on {{branch}}: bring {{base_branch}} into this \
        branch, work through the conflicts, commit, and push {{branch}}, so the conflict is gone \
        for everybody rather than only here.

        Do not merge the merge request.
        """,
    ]
}
