import Foundation

public struct PiSessionExtension: Sendable, Equatable {
    public let text: String
    public let environment: [String: String]
    public let skipped: [MCPSkip]

    public static func text(registering lines: [String]) -> String {
        "export default function (pi) {\n" + lines.map { "  \($0)\n" }.joined() + "}\n"
    }

    public static func build(
        gateway: GatewayLaunch?, bridge: BridgeAttachment?, servers: [MCPServerLaunch], maxTokens: Int? = nil
    ) -> PiSessionExtension? {
        let mcp = MCPInjection.pi(bridge: bridge, servers: servers)
        var lines: [String] = []
        var environment: [String: String] = [:]
        if let gateway {
            lines.append(PiGatewayExtension.registration(for: gateway, maxTokens: maxTokens))
            environment = PiGatewayExtension.environment(for: gateway)
        }
        lines += mcp.registrations
        guard !lines.isEmpty else { return nil }
        return PiSessionExtension(
            text: text(registering: lines),
            environment: environment.merging(mcp.environment) { _, mcp in mcp },
            skipped: mcp.skipped
        )
    }

    public func write(sessionID: SessionID, in base: String = NSTemporaryDirectory()) throws -> String {
        let directory = AgentScratchDirectory.make(in: base)
        let path = (directory as NSString).appendingPathComponent("pi-session-\(sessionID.rawValue).ts")
        try? FileManager.default.removeItem(atPath: path)
        guard FileManager.default.createFile(
            atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]
        ) else { throw CocoaError(.fileWriteUnknown) }
        return path
    }
}
