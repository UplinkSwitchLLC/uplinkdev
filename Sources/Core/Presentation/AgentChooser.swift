public enum AgentReadiness: String, Sendable, CaseIterable {
    case connected
    case installed
    case notInstalled
    case checking

    public init(_ connection: AgentStatus.Connection?) {
        switch connection {
        case .connected: self = .connected
        case .installed: self = .installed
        case .notInstalled: self = .notInstalled
        case nil: self = .checking
        }
    }

    public var title: String {
        switch self {
        case .connected: "Connected"
        case .installed: "Installed"
        case .notInstalled: "Not installed"
        case .checking: "Checking"
        }
    }

    public var isReady: Bool { self == .connected }
}

public struct AgentTileState: Sendable, Equatable {
    public var readiness: AgentReadiness
    public var caption: String

    public init(readiness: AgentReadiness, caption: String) {
        self.readiness = readiness
        self.caption = caption
    }

    public var canSignIn: Bool { readiness == .connected || readiness == .installed }
}

public struct AgentSetupFacts: Sendable, Equatable {
    public var usableProviders: Int?
    public var customAgents: Int?

    public init(usableProviders: Int? = nil, customAgents: Int? = nil) {
        self.usableProviders = usableProviders
        self.customAgents = customAgents
    }

    public static func usableProviders(in configuration: GatewayConfiguration, keyed: Set<GatewayProviderID>) -> Int {
        configuration.providers.filter { provider in
            provider.isEnabled && (provider.apiKeyRef == nil || keyed.contains(provider.id))
        }.count
    }
}

public enum AgentChooser {
    public static let tileMinimum = 150.0
    public static let spacing = 8.0
    public static let needsProvider = "Needs a provider"
    public static let noneDefined = "None defined"
    public static let groupLabel = "Agent"

    public static func spokenValue(caption: String, index: Int, count: Int) -> String {
        "\(caption), \(index + 1) of \(count)"
    }

    public static func state(
        of kind: AgentKind, status: AgentStatus?, isLoading: Bool, facts: AgentSetupFacts
    ) -> AgentTileState {
        switch kind {
        case .native:
            guard let count = facts.usableProviders else { return AgentTileState(readiness: .checking, caption: AgentReadiness.checking.title) }
            guard count > 0 else { return AgentTileState(readiness: .installed, caption: needsProvider) }
            return AgentTileState(readiness: .connected, caption: count == 1 ? "Ready on 1 provider" : "Ready on \(count) providers")
        case .custom:
            guard let count = facts.customAgents else { return AgentTileState(readiness: .checking, caption: AgentReadiness.checking.title) }
            guard count > 0 else { return AgentTileState(readiness: .notInstalled, caption: noneDefined) }
            return AgentTileState(readiness: .connected, caption: "\(count) defined")
        default:
            let readiness: AgentReadiness = isLoading ? .checking : AgentReadiness(status?.connection ?? .notInstalled)
            return AgentTileState(readiness: readiness, caption: caption(readiness, version: status?.version))
        }
    }

    public enum Move: Sendable {
        case left
        case right
        case up
        case down
        case first
        case last
    }

    public static func columns(in width: Double, count: Int, tileMinimum: Double = tileMinimum, spacing: Double = spacing) -> Int {
        guard count > 0, width.isFinite, tileMinimum > 0 else { return 1 }
        let fitting = Int(((width + spacing) / (tileMinimum + spacing)).rounded(.down))
        return min(count, max(1, fitting))
    }

    public static func moved(_ move: Move, from index: Int, columns: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let current = min(max(0, index), count - 1)
        let across = max(1, columns)
        let target = switch move {
        case .left: current - 1
        case .right: current + 1
        case .up: current - across
        case .down: current + across
        case .first: 0
        case .last: count - 1
        }
        return (0..<count).contains(target) ? target : current
    }

    public static func matching(_ typed: String, after current: AgentKind, in kinds: [AgentKind] = AgentKind.allCases) -> AgentKind? {
        let prefix = typed.lowercased()
        guard !prefix.isEmpty, let start = kinds.firstIndex(of: current) else { return nil }
        let order = kinds[(start + 1)...] + kinds[...start]
        return order.first { $0.label.lowercased().hasPrefix(prefix) }
    }

    public static func caption(_ readiness: AgentReadiness, version: String?) -> String {
        guard readiness != .notInstalled, readiness != .checking, let version, !version.isEmpty else {
            return readiness.title
        }
        return "\(readiness.title) \u{00B7} \(version)"
    }

    public static func summary(_ readiness: [AgentReadiness]) -> String {
        guard !readiness.isEmpty else { return "" }
        if readiness.contains(.checking) { return "Looking for \(readiness.count) agents on this Mac" }
        let counted: [(AgentReadiness, String, String)] = [
            (.connected, "ready", "ready"),
            (.installed, "needs setting up", "need setting up"),
            (.notInstalled, "not installed", "not installed"),
        ]
        return counted.compactMap { state, one, many in
            let count = readiness.filter { $0 == state }.count
            return count > 0 ? "\(count) \(count == 1 ? one : many)" : nil
        }
        .joined(separator: " \u{00B7} ")
    }
}
