import Foundation

public extension LaunchFacts {
    static func branches(in repoPath: String) async -> Set<String>? {
        guard let local = try? await Git.branches(of: repoPath) else { return nil }
        let references = (try? await Git.remoteBranches(of: repoPath)) ?? []
        let remotes = (try? await Git.remoteNames(of: repoPath)) ?? []
        let remote = WorkspaceStartContext.primaryRemoteBranches(references: references, remoteNames: remotes)
        return Set(local + remote)
    }
}
