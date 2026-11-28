import Foundation

public struct MCPServerDefinition: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Transport: Codable, Equatable, Hashable, Sendable {
        case stdio(command: String, arguments: [String], environment: [String: String])
        case http(url: String, headers: [String: String])
        case sse(url: String, headers: [String: String])

        public var kind: MCPTransportKind {
            switch self {
            case .stdio: .stdio
            case .http: .http
            case .sse: .sse
            }
        }

        public var values: [String: String] {
            switch self {
            case .stdio(_, _, let environment): environment
            case .http(_, let headers), .sse(_, let headers): headers
            }
        }

        public var target: String {
            switch self {
            case .stdio(let command, let arguments, _): ([command] + arguments).joined(separator: " ")
            case .http(let url, _), .sse(let url, _): url
            }
        }

        public func replacingValues(_ values: [String: String]) -> Transport {
            switch self {
            case .stdio(let command, let arguments, _): .stdio(command: command, arguments: arguments, environment: values)
            case .http(let url, _): .http(url: url, headers: values)
            case .sse(let url, _): .sse(url: url, headers: values)
            }
        }
    }

    public static let keychainPrefix = CustomAgent.keychainPrefix

    public var id: MCPServerID
    public var name: String
    public var transport: Transport
    public var isEnabled: Bool

    public init(id: MCPServerID = .new(), name: String, transport: Transport, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.transport = transport
        self.isEnabled = isEnabled
    }

    public func secretReference(for name: String) -> String {
        let part = transport.kind == .stdio ? "env" : "header"
        return "mcp.\(id.rawValue).\(part).\(name)"
    }

    public static func reference(in value: String) -> String? {
        guard value.hasPrefix(keychainPrefix) else { return nil }
        return String(value.dropFirst(keychainPrefix.count))
    }

    public func storingSecret(_ secret: String, as name: String, in secrets: GatewaySecrets) throws -> MCPServerDefinition {
        let reference = secretReference(for: name)
        try secrets.write(reference, secret)
        var values = transport.values
        values[name] = Self.keychainPrefix + reference
        var stored = self
        stored.transport = transport.replacingValues(values)
        return stored
    }

    public func forgettingSecrets(in secrets: GatewaySecrets) throws {
        for value in transport.values.values {
            guard let reference = Self.reference(in: value), reference.hasPrefix("mcp.\(id.rawValue).") else { continue }
            try secrets.delete(reference)
        }
    }
}

public enum MCPTransportKind: String, Codable, CaseIterable, Sendable, Hashable {
    case stdio
    case http
    case sse
}
