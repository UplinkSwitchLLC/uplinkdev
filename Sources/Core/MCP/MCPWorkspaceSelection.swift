import Foundation

public struct MCPWorkspaceSelection: Codable, Equatable, Hashable, Sendable {
    public private(set) var switchedOff: [MCPServerID]
    public private(set) var switchedOn: [MCPServerID]

    public init(switchedOff: [MCPServerID] = [], switchedOn: [MCPServerID] = []) {
        self.switchedOff = Array(Set(switchedOff)).sorted()
        self.switchedOn = Array(Set(switchedOn).subtracting(switchedOff)).sorted()
    }

    public var isEmpty: Bool { switchedOff.isEmpty && switchedOn.isEmpty }

    public func uses(_ server: MCPServerDefinition) -> Bool {
        if switchedOff.contains(server.id) { return false }
        if switchedOn.contains(server.id) { return true }
        return server.isEnabled
    }

    public func setting(_ server: MCPServerDefinition, on: Bool) -> MCPWorkspaceSelection {
        let off = switchedOff.filter { $0 != server.id }
        let onList = switchedOn.filter { $0 != server.id }
        guard on != server.isEnabled else { return MCPWorkspaceSelection(switchedOff: off, switchedOn: onList) }
        return on
            ? MCPWorkspaceSelection(switchedOff: off, switchedOn: onList + [server.id])
            : MCPWorkspaceSelection(switchedOff: off + [server.id], switchedOn: onList)
    }

    public static func key(for workspaceID: WorkspaceID) -> String {
        "mcp.workspace.\(workspaceID.rawValue)"
    }

    public static func decode(_ raw: String?) -> MCPWorkspaceSelection {
        guard let raw, let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(MCPWorkspaceSelection.self, from: data)
        else { return MCPWorkspaceSelection() }
        return MCPWorkspaceSelection(switchedOff: decoded.switchedOff, switchedOn: decoded.switchedOn)
    }

    public func encoded() -> String? {
        guard !isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(for workspaceID: WorkspaceID, from store: Store) async -> MCPWorkspaceSelection {
        decode(try? await store.setting(key(for: workspaceID)))
    }

    public func save(for workspaceID: WorkspaceID, to store: Store) async throws {
        try await store.setSetting(Self.key(for: workspaceID), encoded())
    }
}
