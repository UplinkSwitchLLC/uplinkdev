import Foundation

extension MCPInjection {
    public struct PiRegistrations: Sendable, Equatable {
        public let registrations: [String]
        public let environment: [String: String]
        public let skipped: [MCPSkip]
    }

    public static func pi(bridge: BridgeAttachment?, servers: [MCPServerLaunch]) -> PiRegistrations {
        var registrations: [String] = []
        var environment: [String: String] = [:]
        var skipped: [MCPSkip] = []
        var book = SecretBook()
        if let bridge {
            let variables = bridge.environment.keys.sorted()
            registrations.append(registration(BridgeRegistration.serverName, .fields([
                "command": .string(bridge.shimPath),
                "args": .array([]),
                "env": .object(variables.map { GatewayJSONField($0, .string("${\($0)}")) }),
                "exposure": .string("direct"),
            ])))
            environment.merge(bridge.environment) { _, bridge in bridge }
        }
        for server in servers {
            if let reason = MCPHarness.pi.refusal(of: server.transport.kind) {
                skipped.append(MCPSkip(server: server.name, harness: .pi, reason: reason))
                continue
            }
            switch server.transport {
            case .stdio(let command, let arguments, let values):
                registrations.append(registration(server.name, .fields([
                    "command": .string(command),
                    "args": .array(arguments.map(GatewayJSON.string)),
                    "env": .object(values.map { GatewayJSONField($0.name, .string(book.expanded($0))) }),
                ])))
            case .http(let url, let headers), .sse(let url, let headers):
                registrations.append(registration(server.name, .fields([
                    "url": .string(url),
                    "headers": .object(headers.map { GatewayJSONField($0.name, .string(book.expanded($0))) }),
                ])))
            }
        }
        return PiRegistrations(
            registrations: registrations,
            environment: environment.merging(book.environment) { _, book in book },
            skipped: skipped
        )
    }

    static func registration(_ name: String, _ configuration: GatewayJSON) -> String {
        "pi.registerMcpServer(\(GatewayJSON.string(name).text), \(configuration.text));"
    }
}
