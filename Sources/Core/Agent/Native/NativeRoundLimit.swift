import Foundation

public enum NativeRoundLimit {
    public static let settingKey = "native.maxRounds"
    public static let defaultLimit = 200
    public static let range = 1 ... 10_000

    public static func stored(in store: Store) async -> Int {
        guard let saved = try? await store.setting(settingKey), let value = Int(saved) else { return defaultLimit }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    public static func save(_ limit: Int?, in store: Store) async throws {
        let value = limit.map { min(max($0, range.lowerBound), range.upperBound) }
        try await store.setSetting(settingKey, value == nil || value == defaultLimit ? nil : value.map(String.init))
    }
}
