import Foundation

public enum ChildPermissionCeiling {
    public enum Authority: Sendable, Equatable {
        case ownersClient
        case unaskedOrchestrator
        case chat(PermissionMode)
    }

    public static func rank(_ mode: PermissionMode) -> Int {
        switch mode {
        case .plan: 0
        case .auto, .acceptEdits, .autoReview: 1
        case .bypassPermissions: 2
        }
    }

    public static func allows(_ requested: PermissionMode, on agent: AgentKind, under authority: Authority) -> Bool {
        switch authority {
        case .ownersClient, .unaskedOrchestrator: true
        case .chat(let own): rank(requested.nearest(on: agent)) <= rank(own)
        }
    }

    public static func refusal(_ requested: PermissionMode, on agent: AgentKind, under authority: Authority) -> String? {
        guard !allows(requested, on: agent, under: authority), case .chat(let own) = authority else { return nil }
        return "A workspace you start may not run with more permission than you have. You run in "
            + "'\(own.rawValue)', so '\(requested.rawValue)' is refused. Leave permission_mode out to give it "
            + "your own mode, or name 'plan' or a mode no wider than yours."
    }

    public static func authority(of identity: BridgeIdentity, store: Store) async throws -> Authority {
        guard let sessionID = identity.sessionID else { return .ownersClient }
        guard let session = try await store.session(id: sessionID) else {
            return .chat(AppDefaults.fallbackPermissionMode)
        }
        if let workspaceID = session.workspaceID,
           let workspace = try await store.workspace(id: workspaceID),
           workspace.isOrchestrator,
           await OrchestratorUnaskedCommands.isOn(repoID: workspace.repoID, in: store) {
            return .unaskedOrchestrator
        }
        return .chat(session.permissionMode)
    }

    public static let description =
        "A child may not run with more permission than the chat that starts it: 'plan' is the narrowest, "
            + "'auto', 'acceptEdits' and 'autoReview' are one step, and 'bypassPermissions' is the widest. "
            + "The owner's own client, and a project's orchestrator whose project lets it run commands "
            + "without asking, may start a child in any mode."
}
