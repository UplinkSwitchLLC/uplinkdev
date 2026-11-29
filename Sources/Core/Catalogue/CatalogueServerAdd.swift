import Foundation

public enum CatalogueServerAdd {
    public enum Trouble: Error, Equatable, Sendable {
        case problems([String])
        case secretNotStored(String)
        case notSaved
    }

    public static func add(
        _ server: CatalogueServer,
        inputs given: [String: String],
        everywhere: Bool,
        workspace: WorkspaceID?,
        store: Store,
        secrets: GatewaySecrets
    ) async -> Result<MCPServerDefinition, Trouble> {
        let problems = server.problems(with: given)
        guard problems.isEmpty else { return .failure(.problems(problems)) }
        let id = MCPServerID.new()
        let draft = server.draft(given, in: MCPHub(), id: id, isEnabled: everywhere)
        let stored: MCPServerDefinition
        do {
            stored = try draft.stored(in: secrets)
        } catch {
            for name in draft.secretNames { try? secrets.delete(draft.definition.secretReference(for: name)) }
            return .failure(.secretNotStored(draft.secretNames.first ?? server.name))
        }
        let saved: MCPServerDefinition
        do {
            let raw = try await store.updateSetting(MCPHub.key) { raw in
                var hub = MCPHub.decode(raw)
                var named = stored
                named.name = MCPServerImport.freeName(for: server.id.rawValue, in: hub)
                hub.save(named)
                return hub.encoded()
            }
            guard let added = MCPHub.decode(raw).server(id: id) else { throw Trouble.notSaved }
            saved = added
        } catch {
            try? stored.forgettingSecrets(in: secrets)
            return .failure(.notSaved)
        }
        if let workspace {
            do {
                _ = try await store.updateSetting(MCPWorkspaceSelection.key(for: workspace)) { raw in
                    MCPWorkspaceSelection.decode(raw).setting(saved, on: true).encoded()
                }
            } catch {
                return .failure(.notSaved)
            }
        }
        return .success(saved)
    }
}
