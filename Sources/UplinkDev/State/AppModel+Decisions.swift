import Core
import Foundation

extension AppModel {
    func isWaitingOnOwner(_ workspace: Workspace) -> Bool {
        isAwaitingPermission(workspace) || DecisionModel.shared.isWaiting(workspace.id)
    }

    func openDecisionChat(_ workspaceID: WorkspaceID, _ sessionID: SessionID) async {
        guard let workspace = workspaces.first(where: { $0.id == workspaceID }) else { return }
        if let profile = repos.first(where: { $0.id == workspace.repoID })?.profileID, profile != activeProfileID {
            await switchProfile(to: profile)
        }
        model(for: workspace).activeSessionID = sessionID
        await open(workspaceID: workspaceID)
    }
}
