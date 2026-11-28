import Foundation

public enum MCPInjection {
    public static let secretPrefix = "UPLINKDEV_MCP_SECRET_"

    public struct Claude: Sendable, Equatable {
        public let config: Data
        public let environment: [String: String]
    }

    struct SecretBook {
        private(set) var environment: [String: String] = [:]

        mutating func variable(holding value: String) -> String {
            let name = MCPInjection.secretPrefix + String(environment.count + 1)
            environment[name] = value
            return name
        }

        mutating func expanded(_ value: MCPLaunchValue) -> String {
            value.isSecret ? "${\(variable(holding: value.value))}" : value.value
        }
    }

    public static func claude(bridge: BridgeAttachment?, servers: [MCPServerLaunch]) throws -> Claude {
        var entries: [String: Any] = [:]
        var book = SecretBook()
        for server in servers {
            switch server.transport {
            case .stdio(let command, let arguments, let environment):
                entries[server.name] = [
                    "command": command,
                    "args": arguments,
                    "env": environment.reduce(into: [String: String]()) { $0[$1.name] = book.expanded($1) },
                ] as [String: Any]
            case .http(let url, let headers), .sse(let url, let headers):
                entries[server.name] = [
                    "type": server.transport.kind == .http ? "http" : "sse",
                    "url": url,
                    "headers": headers.reduce(into: [String: String]()) { $0[$1.name] = book.expanded($1) },
                ] as [String: Any]
            }
        }
        if let bridge {
            entries[BridgeRegistration.serverName] = [
                "command": bridge.shimPath,
                "args": [String](),
                "env": bridge.environment,
            ] as [String: Any]
        }
        let document: [String: Any] = ["mcpServers": entries]
        return Claude(
            config: try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]),
            environment: book.environment
        )
    }

    public static func writeClaudeConfig(
        bridge: BridgeAttachment?,
        servers: [MCPServerLaunch],
        sessionID: SessionID,
        directory: String
    ) throws -> (path: String, environment: [String: String]) {
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let path = (directory as NSString).appendingPathComponent("\(sessionID).mcp.json")
        let built = try claude(bridge: bridge, servers: servers)
        try built.config.write(to: URL(fileURLWithPath: path), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        return (path, built.environment)
    }

    public static func claudeDirectory(bridgeConfigPath: String?) -> String {
        bridgeConfigPath.map { ($0 as NSString).deletingLastPathComponent } ?? AgentScratchDirectory.current()
    }
}
