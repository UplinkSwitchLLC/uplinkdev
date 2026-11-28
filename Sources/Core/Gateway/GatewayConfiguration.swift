import Foundation

public struct GatewayRouteTarget: Codable, Sendable, Hashable {
    public var provider: GatewayProviderID
    public var model: String
    public var reasoningEffort: String?

    public init(provider: GatewayProviderID, model: String, reasoningEffort: String? = nil) {
        self.provider = provider
        self.model = model
        self.reasoningEffort = reasoningEffort
    }

    public var label: String { "\(provider.rawValue)/\(model)" }
}

public struct GatewayModelAlias: Codable, Sendable, Hashable, Identifiable {
    public var alias: String
    public var primary: GatewayRouteTarget
    public var fallbacks: [GatewayRouteTarget]
    public var pinsConversations: Bool
    public var failsOver: Bool
    public var maxRequestCost: Double?

    public var id: String { alias }

    public init(
        alias: String,
        primary: GatewayRouteTarget,
        fallbacks: [GatewayRouteTarget] = [],
        pinsConversations: Bool = true,
        failsOver: Bool = true,
        maxRequestCost: Double? = nil
    ) {
        self.alias = alias
        self.primary = primary
        self.fallbacks = fallbacks
        self.pinsConversations = pinsConversations
        self.failsOver = failsOver
        self.maxRequestCost = maxRequestCost
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        alias = try container.decode(String.self, forKey: .alias)
        primary = try container.decode(GatewayRouteTarget.self, forKey: .primary)
        fallbacks = try container.decodeIfPresent([GatewayRouteTarget].self, forKey: .fallbacks) ?? []
        pinsConversations = try container.decodeIfPresent(Bool.self, forKey: .pinsConversations) ?? true
        failsOver = try container.decodeIfPresent(Bool.self, forKey: .failsOver) ?? true
        maxRequestCost = try container.decodeIfPresent(Double.self, forKey: .maxRequestCost)
    }

    public var targets: [GatewayRouteTarget] { [primary] + fallbacks }
}

public struct GatewayBudgetLimits: Codable, Sendable, Hashable {
    public var globalDaily: Double?
    public var workspaceDaily: Double?

    public init(globalDaily: Double? = nil, workspaceDaily: Double? = nil) {
        self.globalDaily = globalDaily
        self.workspaceDaily = workspaceDaily
    }
}

public struct GatewayConfiguration: Codable, Sendable, Hashable {
    public static let settingKey = "gateway.configuration"
    public static let defaultPort: UInt16 = 41_414
    public static let defaultCaptureLimit = 200

    public var isEnabled: Bool
    public var port: UInt16
    public var providers: [GatewayProvider]
    public var aliases: [GatewayModelAlias]
    public var budget: GatewayBudgetLimits
    public var capturesBodies: Bool
    public var captureLimit: Int

    public init(
        isEnabled: Bool = true,
        port: UInt16 = GatewayConfiguration.defaultPort,
        providers: [GatewayProvider] = [],
        aliases: [GatewayModelAlias] = [],
        budget: GatewayBudgetLimits = .init(),
        capturesBodies: Bool = false,
        captureLimit: Int = GatewayConfiguration.defaultCaptureLimit
    ) {
        self.isEnabled = isEnabled
        self.port = port
        self.providers = providers
        self.aliases = aliases
        self.budget = budget
        self.capturesBodies = capturesBodies
        self.captureLimit = captureLimit
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        port = try container.decodeIfPresent(UInt16.self, forKey: .port) ?? Self.defaultPort
        providers = try container.decodeIfPresent([GatewayProvider].self, forKey: .providers) ?? []
        aliases = try container.decodeIfPresent([GatewayModelAlias].self, forKey: .aliases) ?? []
        budget = try container.decodeIfPresent(GatewayBudgetLimits.self, forKey: .budget) ?? .init()
        capturesBodies = try container.decodeIfPresent(Bool.self, forKey: .capturesBodies) ?? false
        captureLimit = try container.decodeIfPresent(Int.self, forKey: .captureLimit) ?? Self.defaultCaptureLimit
    }

    public func provider(_ id: GatewayProviderID) -> GatewayProvider? {
        providers.first { $0.id == id }
    }

    public func alias(named name: String) -> GatewayModelAlias? {
        aliases.first { $0.alias == name }
    }

    public static func decode(_ raw: String?) -> GatewayConfiguration {
        guard let raw, let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(GatewayConfiguration.self, from: data)
        else { return GatewayConfiguration() }
        return decoded
    }

    public func encoded() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(from store: Store) async -> GatewayConfiguration {
        decode(try? await store.setting(settingKey))
    }

    public func save(to store: Store) async throws {
        try await store.setSetting(Self.settingKey, encoded())
    }

    public enum Problem: Equatable, Sendable {
        case emptyAlias
        case duplicateAlias(String)
        case aliasShadowsProvider(String)
        case unknownProvider(alias: String, provider: GatewayProviderID)
        case emptyModel(alias: String)
        case badBaseURL(GatewayProviderID)

        public var sentence: String {
            switch self {
            case .emptyAlias:
                "An alias needs a name."
            case .duplicateAlias(let name):
                "The alias \(name) is defined twice."
            case .aliasShadowsProvider(let name):
                "The alias \(name) contains a slash, which is how a provider's own model is addressed."
            case .unknownProvider(let alias, let provider):
                "The alias \(alias) routes to \(provider.rawValue), which is not a provider here."
            case .emptyModel(let alias):
                "The alias \(alias) has a route with no model."
            case .badBaseURL(let provider):
                "The base URL of \(provider.rawValue) is not an http or https address."
            }
        }
    }

    public var problems: [Problem] {
        var found: [Problem] = []
        var seen = Set<String>()
        for alias in aliases {
            let name = alias.alias.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { found.append(.emptyAlias) }
            if !seen.insert(name).inserted { found.append(.duplicateAlias(name)) }
            if name.contains("/") { found.append(.aliasShadowsProvider(name)) }
            for target in alias.targets {
                if provider(target.provider) == nil {
                    found.append(.unknownProvider(alias: name, provider: target.provider))
                }
                if target.model.trimmingCharacters(in: .whitespaces).isEmpty {
                    found.append(.emptyModel(alias: name))
                }
            }
        }
        for provider in providers {
            let scheme = URL(string: provider.trimmedBase)?.scheme?.lowercased()
            if scheme != "http", scheme != "https" { found.append(.badBaseURL(provider.id)) }
        }
        return found
    }
}
