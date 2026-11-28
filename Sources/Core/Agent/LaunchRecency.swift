import Foundation

public struct LaunchRecency: Codable, Equatable, Sendable {
    public static let key = "launch.recentPresets"
    public static let limit = 20

    public private(set) var recent: [ModelPresetID]

    public init(recent: [ModelPresetID] = []) {
        var seen: Set<ModelPresetID> = []
        self.recent = Array(recent.filter { seen.insert($0).inserted }.prefix(Self.limit))
    }

    public func noting(_ id: ModelPresetID) -> LaunchRecency {
        LaunchRecency(recent: [id] + recent)
    }

    public func ordered(_ list: ModelPresetList) -> [ModelPreset] {
        let defaultPreset = list.defaultPreset.map { [$0] } ?? []
        let rest = list.presets.filter { $0.id != list.defaultID }
        let used = recent.compactMap { id in rest.first { $0.id == id } }
        let unused = rest.filter { !recent.contains($0.id) }
        return defaultPreset + used + unused
    }

    public static func decode(_ raw: String?) -> LaunchRecency {
        guard let raw, let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LaunchRecency.self, from: data)
        else { return LaunchRecency() }
        return LaunchRecency(recent: decoded.recent)
    }

    public func encoded() -> String? {
        guard !recent.isEmpty, let data = try? JSONEncoder().encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(from store: Store) async -> LaunchRecency {
        decode(try? await store.setting(key))
    }

    public static func note(_ id: ModelPresetID, in store: Store) async throws {
        try await load(from: store).noting(id).save(to: store)
    }

    public func save(to store: Store) async throws {
        try await store.setSetting(Self.key, encoded())
    }
}
