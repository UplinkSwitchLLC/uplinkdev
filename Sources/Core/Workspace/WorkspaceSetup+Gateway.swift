import Foundation

extension WorkspaceSetup {
    public struct Gateway: Codable, Sendable, Equatable {
        public var enabled: Bool?
        public var port: UInt16?
        public var providers: [Provider]?
        public var aliases: [GatewayModelAlias]?
        public var removeProviders: [String]?

        public init(
            enabled: Bool? = nil, port: UInt16? = nil, providers: [Provider]? = nil,
            aliases: [GatewayModelAlias]? = nil, removeProviders: [String]? = nil
        ) {
            self.enabled = enabled
            self.port = port
            self.providers = providers
            self.aliases = aliases
            self.removeProviders = removeProviders
        }
    }

    public struct Provider: Codable, Sendable, Equatable {
        public var id: GatewayProviderID
        public var name: String?
        public var wire: GatewayWireProtocol?
        public var baseURL: String?
        public var key: String?
        public var keyFile: String?
        public var authStyle: GatewayAuthStyle?
        public var headers: [String: String]?
        public var discoversModels: Bool?
        public var models: [GatewayModelDefinition]?
        public var enabled: Bool?

        enum CodingKeys: String, CodingKey {
            case id, name, baseURL, key, keyFile, authStyle, headers, discoversModels, models, enabled
            case wire = "protocol"
        }

        public init(
            id: String, name: String? = nil, wire: GatewayWireProtocol? = nil, baseURL: String? = nil,
            key: String? = nil, keyFile: String? = nil, authStyle: GatewayAuthStyle? = nil,
            headers: [String: String]? = nil, discoversModels: Bool? = nil,
            models: [GatewayModelDefinition]? = nil, enabled: Bool? = nil
        ) {
            self.id = GatewayProviderID(id)
            self.name = name
            self.wire = wire
            self.baseURL = baseURL
            self.key = key
            self.keyFile = keyFile
            self.authStyle = authStyle
            self.headers = headers
            self.discoversModels = discoversModels
            self.models = models
            self.enabled = enabled
        }

        public var providerID: GatewayProviderID {
            GatewayProviderID(id.rawValue.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        public var keyReference: String? {
            key.flatMap(MCPServerDefinition.reference(in:)).map { $0.trimmingCharacters(in: .whitespaces) }
        }

        public var secretHeaders: [String] {
            (headers ?? [:]).keys.filter { MCPServerImport.looksSecret($0, in: .http) }.sorted()
        }
    }

    var gatewayProblems: [String] {
        guard let gateway else { return [] }
        var problems: [String] = []
        var seen = Set<String>()
        for provider in gateway.providers ?? [] {
            let id = provider.providerID.rawValue
            if id.isEmpty { problems.append("A gateway provider has no id.") }
            if id.contains("/") { problems.append("The gateway provider id \(id) contains a slash.") }
            if !seen.insert(id).inserted { problems.append("The gateway provider \(id) is listed twice.") }
            if let key = provider.key, provider.keyReference?.isEmpty != false {
                let shown = key.hasPrefix(MCPServerDefinition.keychainPrefix) ? key : "a literal value"
                problems.append(
                    "The gateway provider \(id) carries \(shown) as its key. Write it as keychain:<reference>, "
                        + "or name a keyFile the key is read from once."
                )
            }
            for header in provider.secretHeaders {
                problems.append(
                    "The gateway provider \(id) sets the header \(header), which is sent exactly as written, "
                        + "so the file cannot carry it. Put the credential in key or keyFile and choose an authStyle."
                )
            }
            if let file = provider.keyFile, file.trimmingCharacters(in: .whitespaces).isEmpty {
                problems.append("The gateway provider \(id) names an empty keyFile.")
            }
            if let base = provider.baseURL, let parts = URLComponents(string: base) {
                if parts.password != nil || parts.user != nil {
                    problems.append("The base URL of the gateway provider \(id) carries a user or password.")
                }
                for item in parts.queryItems ?? [] where MCPServerImport.looksSecret(item.name, in: .stdio) {
                    problems.append("The base URL of the gateway provider \(id) carries the parameter \(item.name).")
                }
            }
        }
        var aliasSeen = Set<String>()
        for alias in gateway.aliases ?? [] where !aliasSeen.insert(alias.alias.trimmingCharacters(in: .whitespaces)).inserted {
            problems.append("The gateway alias \(alias.alias) is listed twice.")
        }
        for id in gateway.removeProviders ?? [] where seen.contains(id.trimmingCharacters(in: .whitespacesAndNewlines)) {
            problems.append("The gateway provider \(id) is both written and removed.")
        }
        if gateway.port == 0 {
            problems.append("The gateway port 0 would move to a new port on every launch. Name a fixed port.")
        }
        return problems
    }
}
