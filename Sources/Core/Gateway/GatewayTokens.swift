import Foundation
import Synchronization

public enum GatewayCaller: Sendable, Hashable {
    case workspace(WorkspaceID)
    case owner

    public var workspaceID: WorkspaceID? {
        if case .workspace(let id) = self { return id }
        return nil
    }

    public var ledgerKey: String {
        switch self {
        case .workspace(let id): id.rawValue
        case .owner: GatewayBudgetLedger.ownerKey
        }
    }
}

public final class GatewayTokens: Sendable {
    public static let prefix = "udgw-"
    public static let ownerReference = "owner.token"

    private struct State {
        var byToken: [String: WorkspaceID] = [:]
        var byWorkspace: [WorkspaceID: String] = [:]
        var owner: String
    }

    private let state: Mutex<State>

    public init(ownerToken: String = GatewayTokens.mint()) {
        state = Mutex(State(owner: ownerToken))
    }

    public static func mint() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        return prefix + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func ownerToken(in secrets: GatewaySecrets) -> String {
        if let stored = secrets.read(ownerReference), stored.hasPrefix(prefix) { return stored }
        let fresh = mint()
        try? secrets.write(ownerReference, fresh)
        return fresh
    }

    public var ownerToken: String { state.withLock { $0.owner } }

    public func replaceOwnerToken(_ token: String) {
        state.withLock { $0.owner = token }
    }

    public func token(for workspace: WorkspaceID) -> String {
        state.withLock { state in
            if let existing = state.byWorkspace[workspace] { return existing }
            let fresh = Self.mint()
            state.byWorkspace[workspace] = fresh
            state.byToken[fresh] = workspace
            return fresh
        }
    }

    public func revoke(_ workspace: WorkspaceID) {
        state.withLock { state in
            if let token = state.byWorkspace.removeValue(forKey: workspace) { state.byToken[token] = nil }
        }
    }

    public func revokeArchived(in store: Store) async {
        let every = (try? await store.workspaces(includeArchived: true)) ?? []
        for workspace in every where workspace.state == .archived { revoke(workspace.id) }
    }

    public func caller(for token: String?) -> GatewayCaller? {
        guard let token, !token.isEmpty else { return nil }
        return state.withLock { state in
            if let workspace = state.byToken[token] { return .workspace(workspace) }
            return Self.matches(token, state.owner) ? .owner : nil
        }
    }

    static func matches(_ left: String, _ right: String) -> Bool {
        let a = Array(left.utf8)
        let b = Array(right.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }
}
