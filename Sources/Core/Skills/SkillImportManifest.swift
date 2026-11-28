import Foundation

public struct SkillImportRecord: Codable, Hashable, Sendable, Identifiable {
    public var key: String
    public var name: String
    public var source: String
    public var claudePlugin: String?
    public var claudeAccount: AgentAccountID?
    public var copiedSkills: [String]
    public var mcpServers: [MCPServerID]
    public var importedAt: Date

    public var id: String { key }

    public init(
        key: String, name: String, source: String, claudePlugin: String? = nil, claudeAccount: AgentAccountID? = nil,
        copiedSkills: [String] = [], mcpServers: [MCPServerID] = [], importedAt: Date = Date()
    ) {
        self.key = key
        self.name = name
        self.source = source
        self.claudePlugin = claudePlugin
        self.claudeAccount = claudeAccount
        self.copiedSkills = copiedSkills
        self.mcpServers = mcpServers
        self.importedAt = importedAt
    }
}

public struct SkillImportManifest: Codable, Equatable, Sendable {
    public static let key = "skills.imported"

    public private(set) var records: [SkillImportRecord]

    public init(records: [SkillImportRecord] = []) {
        self.records = records
    }

    public mutating func save(_ record: SkillImportRecord) {
        if let index = records.firstIndex(where: { $0.key == record.key }) {
            var merged = record
            let held = records[index]
            if merged.claudePlugin == nil {
                merged.claudePlugin = held.claudePlugin
                merged.claudeAccount = held.claudeAccount
            }
            merged.copiedSkills = held.copiedSkills + record.copiedSkills.filter { !held.copiedSkills.contains($0) }
            merged.mcpServers = held.mcpServers + record.mcpServers.filter { !held.mcpServers.contains($0) }
            records[index] = merged
        } else {
            records.append(record)
        }
    }

    public mutating func remove(key: String) {
        records.removeAll { $0.key == key }
    }

    public static func decode(_ raw: String?) -> SkillImportManifest {
        guard let raw, let data = raw.data(using: .utf8) else { return SkillImportManifest() }
        let decoder = JSONDecoder()
        return (try? decoder.decode(SkillImportManifest.self, from: data)) ?? SkillImportManifest()
    }

    public func encoded() -> String? {
        guard !records.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(from store: Store) async -> SkillImportManifest {
        decode(try? await store.setting(key))
    }

    public func save(to store: Store) async throws {
        try await store.setSetting(Self.key, encoded())
    }
}
