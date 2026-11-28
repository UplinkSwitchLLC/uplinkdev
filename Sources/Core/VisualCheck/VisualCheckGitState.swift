import Foundation

public struct VisualCheckGitState: Sendable, Hashable {
    public let commit: String?
    public let isDirty: Bool

    public init(commit: String?, isDirty: Bool) {
        self.commit = commit
        self.isDirty = isDirty
    }

    public static func read(worktree: String) async -> VisualCheckGitState {
        let commit = try? await Git.headSHA(of: worktree)
        let isDirty = (try? await Git.hasUncommittedChanges(worktree: worktree)) ?? false
        return VisualCheckGitState(commit: commit, isDirty: isDirty)
    }
}
