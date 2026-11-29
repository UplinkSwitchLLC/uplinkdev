import Foundation

public struct ClaudeLaunchSettings: Codable, Equatable, Sendable {
    public static let key = "agents.claudeCode.launchSettings"

    public var plugins: [String: Bool]
    public var disabledSkills: [String]
    public var deniedMCPServers: [String]

    enum CodingKeys: String, CodingKey {
        case plugins
        case disabledSkills
        case deniedMCPServers = "deniedMcpServers"
    }

    public init(plugins: [String: Bool] = [:], disabledSkills: [String] = [], deniedMCPServers: [String] = []) {
        self.plugins = plugins
        self.disabledSkills = disabledSkills
        self.deniedMCPServers = deniedMCPServers
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        plugins = try container.decodeIfPresent([String: Bool].self, forKey: .plugins) ?? [:]
        disabledSkills = try container.decodeIfPresent([String].self, forKey: .disabledSkills) ?? []
        deniedMCPServers = try container.decodeIfPresent([String].self, forKey: .deniedMCPServers) ?? []
    }

    public var isEmpty: Bool {
        plugins.isEmpty && disabledSkills.isEmpty && deniedMCPServers.isEmpty
    }

    public var settingsEntries: [String: Any] {
        var entries: [String: Any] = [:]
        if !plugins.isEmpty { entries["enabledPlugins"] = plugins }
        let skills = disabledSkills.map(Self.cleaned).filter { !$0.isEmpty }
        if !skills.isEmpty {
            entries["skillOverrides"] = Dictionary(skills.map { ($0, "off") }, uniquingKeysWith: { first, _ in first })
        }
        let servers = deniedMCPServers.map(Self.cleaned).filter { !$0.isEmpty }
        if !servers.isEmpty { entries["deniedMcpServers"] = servers.map { ["serverName": $0] } }
        return entries
    }

    static func cleaned(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func decode(_ raw: String?) -> ClaudeLaunchSettings {
        guard let raw, let data = raw.data(using: .utf8),
              let settings = try? JSONDecoder().decode(ClaudeLaunchSettings.self, from: data)
        else { return ClaudeLaunchSettings() }
        return settings
    }

    public func encoded() -> String? {
        guard !isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(from store: Store) async -> ClaudeLaunchSettings {
        decode(try? await store.setting(key))
    }

    public func save(to store: Store) async throws {
        try await store.setSetting(Self.key, encoded())
    }
}
