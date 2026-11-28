import Foundation

public extension AgentKind {
    var asksBeforeBridgeTools: Bool {
        switch self {
        case .claudeCode, .antigravity, .native: true
        case .codex, .grok, .cursor, .openCode, .pi, .kilo, .custom: false
        }
    }
}
