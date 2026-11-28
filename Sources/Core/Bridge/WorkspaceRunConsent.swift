import Foundation

public enum WorkspaceRunConsent {
    public enum Verdict: Sendable, Equatable {
        case runs
        case asksTheOwner
        case refused(String)
    }

    public static func decide(agent: AgentKind, authority: ChildPermissionCeiling.Authority) -> Verdict {
        switch authority {
        case .ownersClient, .unaskedOrchestrator: return .runs
        case .chat(.bypassPermissions): return .runs
        case .chat: return agent.asksBeforeBridgeTools ? .asksTheOwner : .refused(refusal(agent))
        }
    }

    public static func refusal(_ agent: AgentKind) -> String {
        "\(agent.label) runs a bridge tool without showing you a permission card, so workspace_run from this chat "
            + "would run a shell command nobody approved. It is refused. To allow it, set this chat's permission mode "
            + "to Bypass permissions, or, for a project's orchestrator, turn on Run commands without asking in the "
            + "project's settings."
    }

    public static func verdict(for identity: BridgeIdentity, store: Store) async throws -> Verdict {
        guard identity.role == .workspace, let sessionID = identity.sessionID else { return .runs }
        let agent = try await store.session(id: sessionID)?.agentKind ?? .claudeCode
        return decide(agent: agent, authority: try await ChildPermissionCeiling.authority(of: identity, store: store))
    }
}
