import Foundation

public struct DecisionReach: Sendable {
    public var workspaces: [WorkspaceID: Workspace]
    public var answerer: DecisionAnswerer

    public static func answering(as identity: BridgeIdentity, store: Store) async throws -> DecisionReach? {
        switch identity.role {
        case .owner:
            let rows = try await BridgeProfileScope.workspaces(for: identity, store: store)
            return DecisionReach(workspaces: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }), answerer: .owner)
        case .workspace:
            guard let own = identity.workspaceID, let caller = try await store.workspace(id: own) else { return nil }
            let rows = caller.isOrchestrator ? try await store.workspaces().filter { $0.origin.parentWorkspaceID == own } : []
            return DecisionReach(workspaces: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }), answerer: .lead(own))
        }
    }

    public func reaches(_ decision: Decision) -> Bool {
        workspaces[decision.workspaceID] != nil
    }

    public func visible(_ decisions: [Decision]) -> [Decision] {
        decisions.filter(reaches)
    }
}
