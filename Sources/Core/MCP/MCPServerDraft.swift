import Foundation

public struct MCPServerDraft: Sendable, Equatable {
    public var id: MCPServerID
    public var name: String
    public var kind: MCPTransportKind
    public var command: String
    public var argumentsText: String
    public var url: String
    public var isEnabled: Bool
    private let originalArguments: [String]

    public init(server: MCPServerDefinition) {
        id = server.id
        name = server.name
        kind = server.transport.kind
        isEnabled = server.isEnabled
        switch server.transport {
        case .stdio(let command, let arguments, _):
            self.command = command
            originalArguments = arguments
            argumentsText = CustomAgentWording.text(of: arguments)
            url = ""
        case .http(let url, _), .sse(let url, _):
            command = ""
            originalArguments = []
            argumentsText = ""
            self.url = url
        }
    }

    public static var blank: MCPServerDraft {
        MCPServerDraft(server: MCPServerDefinition(name: "", transport: .stdio(command: "", arguments: [], environment: [:])))
    }

    public var arguments: [String] {
        argumentsText == CustomAgentWording.text(of: originalArguments)
            ? originalArguments
            : CustomAgentWording.arguments(from: argumentsText)
    }

    public func server(values: [String: String]) -> MCPServerDefinition {
        let transport: MCPServerDefinition.Transport = switch kind {
        case .stdio: .stdio(command: command.trimmingCharacters(in: .whitespaces), arguments: arguments, environment: values)
        case .http: .http(url: url.trimmingCharacters(in: .whitespaces), headers: values)
        case .sse: .sse(url: url.trimmingCharacters(in: .whitespaces), headers: values)
        }
        return MCPServerDefinition(id: id, name: name.trimmingCharacters(in: .whitespaces), transport: transport, isEnabled: isEnabled)
    }
}
