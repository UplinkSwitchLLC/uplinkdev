import Foundation

extension MCPInjection {
    public struct ACP: Sendable, Equatable {
        public let servers: [JSONValue]
        public let skipped: [MCPSkip]
    }

    public static func acp(
        bridge: BridgeAttachment?, servers: [MCPServerLaunch], capabilities: ACPAgentCapabilities
    ) -> ACP {
        var entries = BridgeRegistration.acpServers(bridge)
        var skipped: [MCPSkip] = []
        for server in servers {
            switch server.transport {
            case .stdio(let command, let arguments, let environment):
                entries.append(.object([
                    "name": .string(server.name),
                    "command": .string(command),
                    "args": .array(arguments.map(JSONValue.string)),
                    "env": .array(pairs(environment)),
                ]))
            case .http(let url, let headers), .sse(let url, let headers):
                let kind = server.transport.kind
                let advertised = kind == .http ? capabilities.takesHTTPServers : capabilities.takesSSEServers
                if let reason = MCPHarness.acp.refusal(of: kind, advertised: advertised) {
                    skipped.append(MCPSkip(server: server.name, harness: .acp, reason: reason))
                    continue
                }
                entries.append(.object([
                    "type": .string(kind == .http ? "http" : "sse"),
                    "name": .string(server.name),
                    "url": .string(url),
                    "headers": .array(pairs(headers)),
                ]))
            }
        }
        return ACP(servers: entries, skipped: skipped)
    }

    static func pairs(_ values: [MCPLaunchValue]) -> [JSONValue] {
        values.map { .object(["name": .string($0.name), "value": .string($0.value)]) }
    }
}
