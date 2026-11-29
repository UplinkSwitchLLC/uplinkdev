import Foundation

public struct GatewayCatalogueStatus: Codable, Sendable, Hashable {
    public var provider: GatewayProviderID
    public var fetchedAt: Date
    public var count: Int
    public var failure: String?

    public init(provider: GatewayProviderID, fetchedAt: Date, count: Int, failure: String? = nil) {
        self.provider = provider
        self.fetchedAt = fetchedAt
        self.count = count
        self.failure = failure
    }
}

public struct GatewayProfiles: Codable, Sendable, Hashable {
    public static let settingKey = "gateway.profiles"

    public var profiles: [GatewayProfileKey: GatewayModelProfile]
    public var catalogues: [GatewayProviderID: GatewayCatalogueStatus]

    public init(
        profiles: [GatewayProfileKey: GatewayModelProfile] = [:],
        catalogues: [GatewayProviderID: GatewayCatalogueStatus] = [:]
    ) {
        self.profiles = profiles
        self.catalogues = catalogues
    }

    private struct Stored: Codable {
        var profiles: [GatewayModelProfile]
        var catalogues: [GatewayCatalogueStatus]
    }

    public init(from decoder: Decoder) throws {
        let stored = try Stored(from: decoder)
        profiles = Dictionary(stored.profiles.map { ($0.key, $0) }) { _, later in later }
        catalogues = Dictionary(stored.catalogues.map { ($0.provider, $0) }) { _, later in later }
    }

    public func encode(to encoder: Encoder) throws {
        try Stored(
            profiles: profiles.values.sorted { $0.key < $1.key },
            catalogues: catalogues.values.sorted { $0.provider.rawValue < $1.provider.rawValue }
        ).encode(to: encoder)
    }

    public subscript(key: GatewayProfileKey) -> GatewayModelProfile? {
        profiles[key]
    }

    public func profile(provider: GatewayProviderID, model: String) -> GatewayModelProfile? {
        profiles[GatewayProfileKey(provider: provider, model: model)]
    }

    public mutating func edit(_ key: GatewayProfileKey, _ change: (inout GatewayModelProfile) -> Void) {
        var profile = profiles[key] ?? GatewayModelProfile(key: key)
        change(&profile)
        profiles[key] = profile
    }

    public func models(of provider: GatewayProviderID) -> [GatewayModelProfile] {
        profiles.values.filter { $0.key.provider == provider }.sorted { $0.key < $1.key }
    }

    public mutating func forget(provider: GatewayProviderID) {
        profiles = profiles.filter { $0.key.provider != provider }
        catalogues[provider] = nil
    }

    public static func decode(_ raw: String?) -> GatewayProfiles {
        guard let raw, let data = raw.data(using: .utf8) else { return GatewayProfiles() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(GatewayProfiles.self, from: data)) ?? GatewayProfiles()
    }

    public func encoded() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
