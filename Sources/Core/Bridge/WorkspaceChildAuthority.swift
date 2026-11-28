import Foundation

public enum WorkspaceChildAuthority {
    public enum Caller: Sendable, Equatable {
        case ownersClient
        case workspace(WorkspaceID, isOrchestrator: Bool)
    }

    public enum Verdict: Sendable, Equatable {
        case allowed
        case refused(String)
    }

    public enum Act: Sendable, Equatable {
        case run
        case review
    }

    public static func decide(_ act: Act, by caller: Caller, on target: Workspace) -> Verdict {
        guard target.state != .archived else {
            return .refused("The workspace '\(target.id.rawValue)' is archived, so there is no worktree to act on.")
        }
        switch caller {
        case .ownersClient:
            return .allowed
        case let .workspace(id, isOrchestrator) where id == target.id:
            guard act == .run, isOrchestrator else { return .allowed }
            return .refused(
                "A project's orchestrator does not run commands in its own worktree through workspace_run. "
                    + "Run it in a workspace you started, where the work is."
            )
        case .workspace(let id, _) where target.origin.parentWorkspaceID == id:
            return .allowed
        case .workspace:
            return .refused(
                "You may \(act == .run ? "run commands in" : "review") only your own workspace or one you "
                    + "started with workspace_start, and '\(target.id.rawValue)' is neither. Ask the owner, or "
                    + "the workspace that started it."
            )
        }
    }

    public static func caller(of identity: BridgeIdentity, store: Store) async throws -> Caller? {
        guard let workspaceID = identity.workspaceID else {
            return identity.role == .owner ? .ownersClient : nil
        }
        guard let row = try await store.workspace(id: workspaceID) else { return nil }
        return .workspace(workspaceID, isOrchestrator: row.isOrchestrator)
    }
}
