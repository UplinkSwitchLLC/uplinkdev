import Foundation
import Observation
import Core

@MainActor
@Observable
final class CatalogueModel {
    static let shared = CatalogueModel()

    var isBrowsingServers = false
    var isBrowsingPlugins = false
    var search = ""
    var category: CatalogueCategory?

    var servers: [CatalogueServer] { Catalogue.servers(category: category, search: search) }

    var plugins: [CataloguePlugin] { Catalogue.plugins(search: search) }

    func isAdded(_ server: CatalogueServer) -> Bool {
        Catalogue.isAdded(server, in: MCPHubModel.shared.hub)
    }

    func isInstalled(_ plugin: CataloguePlugin) -> Bool {
        Catalogue.isAdded(plugin, in: SkillLibraryModel.shared.manifest)
    }

    func suggested(for server: CatalogueServer) -> [String: String] {
        server.suggested(home: NSHomeDirectory())
    }

    func problems(for server: CatalogueServer, values: [String: String]) -> [String] {
        server.problems(with: values)
    }

    func add(_ server: CatalogueServer, values: [String: String], everywhere: Bool, workspace: WorkspaceID?) {
        let hub = MCPHubModel.shared
        let draft = server.draft(values, in: hub.hub, isEnabled: everywhere)
        let rows = draft.definition.transport.values.keys.sorted().map { name in
            EnvironmentRow(
                name: name, value: draft.definition.transport.values[name] ?? "",
                isSecret: draft.secretNames.contains(name)
            )
        }
        hub.commit(MCPServerDraft(server: draft.definition), rows: rows)
        if !everywhere, let workspace, let stored = hub.hub.server(id: draft.definition.id) {
            hub.set(stored, on: true, in: workspace)
        }
    }
}
