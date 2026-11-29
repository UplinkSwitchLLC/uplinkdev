import Foundation

public enum GatewayModelName {
    public static let prefix = "gateway:"

    public static func name(in model: String) -> String? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix) else { return nil }
        let name = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    public static func model(for name: String) -> String {
        prefix + name
    }

    public static func isGateway(_ model: String) -> Bool {
        name(in: model) != nil
    }
}

public struct GatewayLaunch: Sendable, Hashable {
    public static let codexProvider = "uplinkdev"
    public static let codexTokenVariable = "UPLINKDEV_GATEWAY_TOKEN"
    public static let inlineProvider = "uplinkdev"

    public var environment: GatewayEnvironment
    public var model: String
    public var offered: [String]
    public var definition: GatewayModelDefinition?
    public var price: ModelPrice?

    public init(
        environment: GatewayEnvironment,
        model: String,
        offered: [String] = [],
        definition: GatewayModelDefinition? = nil,
        price: ModelPrice? = nil
    ) {
        self.environment = environment
        self.model = model
        self.offered = offered
        self.definition = definition
        self.price = price
    }

    public var claudeEnvironment: [String: String] {
        environment.claudeCode(model: model)
    }

    public var codexArguments: [String] {
        let provider = Self.codexProvider
        return [
            "-c", "model_provider=\"\(provider)\"",
            "-c", "model_providers.\(provider).name=\"UplinkDev gateway\"",
            "-c", "model_providers.\(provider).base_url=\"\(environment.openAIBaseURL)\"",
            "-c", "model_providers.\(provider).env_key=\"\(Self.codexTokenVariable)\"",
            "-c", "model_providers.\(provider).wire_api=\"responses\"",
        ]
    }

    public var codexEnvironment: [String: String] {
        [Self.codexTokenVariable: environment.token]
    }

    public var inlineModel: String { "\(Self.inlineProvider)/\(model)" }

    public var inlineConfiguration: String {
        var names = offered
        if !names.contains(model) { names.insert(model, at: 0) }
        return GatewayJSON.fields([
            "provider": .fields([
                Self.inlineProvider: .fields([
                    "npm": .string("@ai-sdk/openai-compatible"),
                    "name": .string("UplinkDev gateway"),
                    "options": .fields([
                        "baseURL": .string(environment.openAIBaseURL),
                        "apiKey": .string(environment.token),
                    ]),
                    "models": .object(names.map { GatewayJSONField($0, .fields(["name": .string($0)])) }),
                ]),
            ]),
        ]).text
    }
}

extension GatewayService {
    public func launch(for session: Session) -> GatewayLaunch? {
        guard let name = GatewayModelName.name(in: session.model) else { return nil }
        let workspace = session.workspaceID ?? WorkspaceID("chat.\(session.id.rawValue)")
        guard let environment = environment(for: workspace) else { return nil }
        let configuration = configuration
        let target = GatewayRouter.resolve(name, in: configuration, profiles: profiles.snapshot)?.targets.first
        return GatewayLaunch(
            environment: environment, model: name, offered: GatewayRouter.modelNames(in: configuration),
            definition: target?.definition, price: target?.price
        )
    }

    public func agentModels() -> [AgentModel] {
        guard status.isRunning else { return [] }
        return GatewayRouter.modelNames(in: configuration).map { name in
            AgentModel(id: GatewayModelName.model(for: name), displayName: "\(name) (gateway)")
        }
    }
}
