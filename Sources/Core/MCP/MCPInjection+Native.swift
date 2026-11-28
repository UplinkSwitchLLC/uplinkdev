import Foundation

extension MCPInjection {
    public struct Native: Sendable, Equatable {
        public let servers: [MCPServerLaunch]
        public let skipped: [MCPSkip]
    }

    public static func native(servers: [MCPServerLaunch]) -> Native {
        var kept: [MCPServerLaunch] = []
        var skipped: [MCPSkip] = []
        for server in servers {
            if let reason = MCPHarness.native.refusal(of: server.transport.kind) {
                skipped.append(MCPSkip(server: server.name, harness: .native, reason: reason))
            } else {
                kept.append(server)
            }
        }
        return Native(servers: kept, skipped: skipped)
    }
}
