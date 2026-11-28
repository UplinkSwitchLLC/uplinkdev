import Foundation

public enum PiGatewayExtension {
    public static let provider = GatewayLaunch.inlineProvider
    public static let tokenVariable = GatewayLaunch.codexTokenVariable
    public static let contextWindow = 128_000
    public static let maxTokens = 16_384

    public static func model(for gateway: GatewayLaunch) -> String {
        "\(provider)/\(gateway.model)"
    }

    public static func modelNames(for gateway: GatewayLaunch) -> [String] {
        var names = gateway.offered
        if !names.contains(gateway.model) { names.insert(gateway.model, at: 0) }
        return names
    }

    public static func text(baseURL: String, models: [String], maxTokens: Int = PiGatewayExtension.maxTokens) -> String {
        PiSessionExtension.text(registering: [registration(baseURL: baseURL, models: models, maxTokens: maxTokens)])
    }

    public static func registration(baseURL: String, models: [String], maxTokens: Int = PiGatewayExtension.maxTokens) -> String {
        let configuration = GatewayJSON.fields([
            "name": .string("UplinkDev gateway"),
            "baseUrl": .string(baseURL),
            "apiKey": .string("$" + tokenVariable),
            "api": .string("openai-completions"),
            "models": .array(models.map { name in
                GatewayJSON.fields([
                    "id": .string(name),
                    "name": .string(name),
                    "reasoning": .bool(false),
                    "input": .array([.string("text")]),
                    "cost": .fields([
                        "input": .integer(0), "output": .integer(0), "cacheRead": .integer(0), "cacheWrite": .integer(0),
                    ]),
                    "contextWindow": .integer(contextWindow),
                    "maxTokens": .integer(maxTokens),
                ])
            }),
        ])
        return "pi.registerProvider(\(GatewayJSON.string(provider).text), \(configuration.text));"
    }

    public static func text(for gateway: GatewayLaunch, maxTokens: Int? = nil) -> String {
        PiSessionExtension.text(registering: [registration(for: gateway, maxTokens: maxTokens)])
    }

    public static func registration(for gateway: GatewayLaunch, maxTokens: Int? = nil) -> String {
        registration(
            baseURL: gateway.environment.openAIBaseURL, models: modelNames(for: gateway),
            maxTokens: maxTokens ?? gateway.definition?.maxOutputTokens ?? PiGatewayExtension.maxTokens
        )
    }

    public static func environment(for gateway: GatewayLaunch) -> [String: String] {
        [tokenVariable: gateway.environment.token]
    }

    public static func write(
        for gateway: GatewayLaunch,
        sessionID: SessionID,
        in base: String = NSTemporaryDirectory(),
        maxTokens: Int? = nil
    ) throws -> String {
        let directory = AgentScratchDirectory.make(in: base)
        let path = (directory as NSString).appendingPathComponent("pi-gateway-\(sessionID.rawValue).ts")
        try Data(text(for: gateway, maxTokens: maxTokens).utf8).write(to: URL(filePath: path), options: .atomic)
        return path
    }
}
