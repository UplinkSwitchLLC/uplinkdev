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

public enum AgentChooser {
    public static let tileMinimum = 150.0
    public static let spacing = 8.0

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
        let counted: [(AgentReadiness, String)] = [
            (.connected, "connected"), (.installed, "installed"), (.notInstalled, "not installed"),
        ]
        return counted.compactMap { state, words in
            let count = readiness.filter { $0 == state }.count
            return count > 0 ? "\(count) \(words)" : nil
        }
        .joined(separator: " \u{00B7} ")
    }
}
