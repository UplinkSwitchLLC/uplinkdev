import Foundation

public enum MCPHarness: String, CaseIterable, Sendable, Hashable {
    case claudeCode
    case codex
    case acp
    case pi
    case native

    public var label: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .acp: "ACP agents"
        case .pi: "Pi"
        case .native: "UplinkDev Agent"
        }
    }

    public static func harness(for kind: AgentKind) -> MCPHarness {
        switch kind {
        case .claudeCode, .cursor: .claudeCode
        case .codex: .codex
        case .grok, .antigravity, .kilo, .openCode, .custom: .acp
        case .pi: .pi
        case .native: .native
        }
    }

    public func refusal(of kind: MCPTransportKind, advertised: Bool = false) -> String? {
        switch (self, kind) {
        case (_, .stdio), (.claudeCode, _): nil
        case (.codex, .sse): "connects to stdio and streamable HTTP servers only."
        case (.pi, .sse): "does not take the legacy SSE transport."
        case (.native, .sse): "speaks stdio and streamable HTTP only."
        case (.acp, .http): advertised ? nil : "did not say it takes HTTP servers."
        case (.acp, .sse): advertised ? nil : "did not say it takes SSE servers."
        case (.codex, .http), (.pi, .http), (.native, .http): nil
        }
    }

    public static func predictedSkips(for server: MCPServerDefinition) -> [MCPSkip] {
        allCases.compactMap { harness in
            let reason = harness == .acp
                ? harness.refusal(of: server.transport.kind).map { _ in acpPrediction(server.transport.kind) }
                : harness.refusal(of: server.transport.kind)
            return reason.map { MCPSkip(server: server.name, harness: harness, reason: $0) }
        }
    }

    static func acpPrediction(_ kind: MCPTransportKind) -> String {
        "get it only when the agent says it takes \(MCPHubWording.shortTransport(kind)) servers."
    }
}

public struct MCPSkip: Sendable, Hashable {
    public let server: String
    public let harness: MCPHarness
    public let reason: String

    public init(server: String, harness: MCPHarness, reason: String) {
        self.server = server
        self.harness = harness
        self.reason = reason
    }
}
