import Foundation

public struct MCPHub: Codable, Equatable, Sendable {
    public static let key = "mcp.servers"

    public private(set) var servers: [MCPServerDefinition]

    public init(servers: [MCPServerDefinition] = []) {
        self.servers = servers
    }

    public func server(id: MCPServerID) -> MCPServerDefinition? {
        servers.first { $0.id == id }
    }

    public mutating func save(_ server: MCPServerDefinition) {
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
    }

    public mutating func delete(id: MCPServerID) {
        servers.removeAll { $0.id == id }
    }

    public func problems(with server: MCPServerDefinition) -> [String] {
        var problems = MCPHubWording.problems(with: server)
        let name = server.name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, servers.contains(where: { $0.id != server.id && Self.folded($0.name) == Self.folded(name) }) {
            problems.append(MCPHubWording.duplicateName(name))
        }
        return problems
    }

    public var problems: [String] {
        servers.flatMap { server in problems(with: server).map { "\(server.name): \($0)" } }
    }

    public func isNameTaken(_ name: String) -> Bool {
        servers.contains { Self.folded($0.name) == Self.folded(name) }
    }

    static func folded(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: "-")
    }

    public func servers(applying selection: MCPWorkspaceSelection) -> [MCPServerDefinition] {
        servers.filter { selection.uses($0) && problems(with: $0).isEmpty }
    }

    public static func decode(_ raw: String?) -> MCPHub {
        guard let raw, let data = raw.data(using: .utf8),
              let hub = try? JSONDecoder().decode(MCPHub.self, from: data)
        else { return MCPHub() }
        return hub
    }

    public func encoded() -> String? {
        guard !servers.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(from store: Store) async -> MCPHub {
        decode(try? await store.setting(key))
    }

    public func save(to store: Store) async throws {
        try await store.setSetting(Self.key, encoded())
    }

    public static func update(in store: Store, _ edit: @escaping @Sendable (inout MCPHub) -> Void) async throws -> MCPHub {
        decode(try await store.updateSetting(key) { raw in
            var current = decode(raw)
            edit(&current)
            return current.encoded()
        })
    }

    public static func servers(for workspaceID: WorkspaceID?, in store: Store) async -> [MCPServerDefinition] {
        let hub = await load(from: store)
        guard !hub.servers.isEmpty else { return [] }
        let selection = if let workspaceID { await MCPWorkspaceSelection.load(for: workspaceID, from: store) } else { MCPWorkspaceSelection() }
        return hub.servers(applying: selection)
    }

    public static func launches(
        for workspaceID: WorkspaceID?, in store: Store, secrets: GatewaySecrets = .keychain()
    ) async -> [MCPServerLaunch] {
        await servers(for: workspaceID, in: store).map { MCPServerLaunch.resolve($0, secrets: secrets) }
    }
}
