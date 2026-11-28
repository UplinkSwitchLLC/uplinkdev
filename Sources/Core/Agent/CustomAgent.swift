import Foundation

public struct CustomAgent: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum ModelMechanism: Codable, Equatable, Hashable, Sendable {
        case none
        case configOption
        case flag(String)
    }

    public var id: CustomAgentID
    public var name: String
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var modelMechanism: ModelMechanism
    public var approveEverythingArguments: [String]
    public var gatewayVariable: String?
    public var gatewayBaseURLVariable: String?
    public var gatewayTokenVariable: String?

    public init(
        id: CustomAgentID = .new(),
        name: String,
        executable: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        modelMechanism: ModelMechanism = .configOption,
        approveEverythingArguments: [String] = [],
        gatewayVariable: String? = nil,
        gatewayBaseURLVariable: String? = nil,
        gatewayTokenVariable: String? = nil
    ) {
        self.id = id
        self.name = name
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.modelMechanism = modelMechanism
        self.approveEverythingArguments = approveEverythingArguments
        self.gatewayVariable = gatewayVariable
        self.gatewayBaseURLVariable = gatewayBaseURLVariable
        self.gatewayTokenVariable = gatewayTokenVariable
    }

    public static let keychainPrefix = "keychain:"

    public var resolvedExecutable: String? {
        let wanted = AgentCatalog.expandingTilde(executable.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !wanted.isEmpty else { return nil }
        return Shell.which(wanted)
    }

    public var launchExecutable: String {
        resolvedExecutable ?? AgentCatalog.expandingTilde(executable.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public var routesThroughGateway: Bool {
        Self.named(gatewayVariable) != nil
            || (Self.named(gatewayBaseURLVariable) != nil && Self.named(gatewayTokenVariable) != nil)
    }

    public func launchEnvironment(secrets: GatewaySecrets) -> [String: String] {
        environment.reduce(into: [:]) { resolved, pair in
            guard pair.value.hasPrefix(Self.keychainPrefix) else {
                resolved[pair.key] = pair.value
                return
            }
            let reference = String(pair.value.dropFirst(Self.keychainPrefix.count))
            if let secret = secrets.read(reference) { resolved[pair.key] = secret }
        }
    }

    public func gatewayEnvironment(for gateway: GatewayLaunch?) -> [String: String] {
        guard let gateway else { return [:] }
        var values: [String: String] = [:]
        if let base = Self.named(gatewayBaseURLVariable), let token = Self.named(gatewayTokenVariable) {
            values[base] = gateway.environment.openAIBaseURL
            values[token] = gateway.environment.token
        }
        return values
    }

    static func named(_ variable: String?) -> String? {
        let trimmed = variable?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
