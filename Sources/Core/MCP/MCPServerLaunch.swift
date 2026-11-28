import Foundation

public struct MCPLaunchValue: Sendable, Hashable {
    public let name: String
    public let value: String
    public let isSecret: Bool

    public init(name: String, value: String, isSecret: Bool = false) {
        self.name = name
        self.value = value
        self.isSecret = isSecret
    }
}

public struct MCPServerLaunch: Sendable, Hashable {
    public enum Transport: Sendable, Hashable {
        case stdio(command: String, arguments: [String], environment: [MCPLaunchValue])
        case http(url: String, headers: [MCPLaunchValue])
        case sse(url: String, headers: [MCPLaunchValue])

        public var kind: MCPTransportKind {
            switch self {
            case .stdio: .stdio
            case .http: .http
            case .sse: .sse
            }
        }
    }

    public let name: String
    public let transport: Transport

    public init(name: String, transport: Transport) {
        self.name = name
        self.transport = transport
    }

    public static func resolve(_ server: MCPServerDefinition, secrets: GatewaySecrets) -> MCPServerLaunch {
        let values = server.transport.values.keys.sorted().compactMap { name -> MCPLaunchValue? in
            let value = server.transport.values[name] ?? ""
            guard let reference = MCPServerDefinition.reference(in: value) else {
                return MCPLaunchValue(name: name, value: value)
            }
            return secrets.read(reference).map { MCPLaunchValue(name: name, value: $0, isSecret: true) }
        }
        let name = server.name.trimmingCharacters(in: .whitespaces)
        switch server.transport {
        case .stdio(let command, let arguments, _):
            return MCPServerLaunch(name: name, transport: .stdio(
                command: command.trimmingCharacters(in: .whitespaces), arguments: arguments, environment: values
            ))
        case .http(let url, _):
            return MCPServerLaunch(name: name, transport: .http(url: url.trimmingCharacters(in: .whitespaces), headers: values))
        case .sse(let url, _):
            return MCPServerLaunch(name: name, transport: .sse(url: url.trimmingCharacters(in: .whitespaces), headers: values))
        }
    }
}
