import Foundation

public enum Catalogue {
    public static let servers: [CatalogueServer] = CatalogueServers.all
    public static let plugins: [CataloguePlugin] = CataloguePlugins.all

    public static func server(_ id: CatalogueEntryID) -> CatalogueServer? {
        servers.first { $0.id == id }
    }

    public static func plugin(_ id: CatalogueEntryID) -> CataloguePlugin? {
        plugins.first { $0.id == id }
    }

    public static func servers(category: CatalogueCategory?, search: String) -> [CatalogueServer] {
        let words = words(in: search)
        return servers.filter { server in
            (category == nil || server.category == category) && words.allSatisfy(server.searchText.contains)
        }
    }

    public static func plugins(search: String) -> [CataloguePlugin] {
        let words = words(in: search)
        return plugins.filter { plugin in words.allSatisfy(plugin.searchText.contains) }
    }

    static func words(in search: String) -> [String] {
        search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func isAdded(_ server: CatalogueServer, in hub: MCPHub) -> Bool {
        hub.servers.contains { server.matches($0) }
    }

    public static func isAdded(_ plugin: CataloguePlugin, in manifest: SkillImportManifest) -> Bool {
        guard let shown = plugin.source?.shown else { return false }
        return manifest.records.contains { $0.source == shown }
    }
}

extension CatalogueServer {
    public func matches(_ definition: MCPServerDefinition) -> Bool {
        switch (launch, definition.transport) {
        case (.stdio(let command, let arguments), .stdio(let given, let givenArguments, _)):
            let literal = arguments.compactMap { argument -> String? in
                if case .text(let text) = argument { return text }
                return nil
            }
            return command == given && Set(literal).isSubset(of: Set(givenArguments))
        case (.http(let url), .http(let given, _)), (.sse(let url), .sse(let given, _)):
            return Self.normalised(url) == Self.normalised(given)
        default:
            return false
        }
    }

    static func normalised(_ url: String) -> String {
        var text = url.trimmingCharacters(in: .whitespaces).lowercased()
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
}
