import Foundation

extension WorkspaceMergeTool {
    static func askGitLab(_ workspace: Workspace) async -> WorkspacePullRequestReading {
        do {
            guard let pullRequest = try await GitLab.snapshot(for: workspace, maxAge: .zero)?.pullRequest else {
                let access = await GitLab.access(directory: workspace.path)
                return access == .ready ? .noPullRequest : .unavailable(access)
            }
            let local = try? await Git.localWork(worktree: workspace.path)
            return .found(pullRequest, local: local)
        } catch {
            let access = await GitLab.access(directory: workspace.path)
            return access == .ready ? .failed(plainly(error, on: .gitLab)) : .unavailable(access)
        }
    }
}
