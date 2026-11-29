import Foundation

public enum InspectorTab: String, Hashable, CaseIterable, Sendable {
    case allFiles = "All files"
    case changes = "Changes"
    case visual = "Visual"
    case side = "Side"
    case tasks = "Tasks"
    case ports = "Ports"
    case wire = "Wire"
    case checks = "Checks"

    public var symbol: String {
        switch self {
        case .allFiles: "list.bullet"
        case .changes: "plus.forwardslash.minus"
        case .visual: "photo.on.rectangle.angled"
        case .side: "arrow.turn.down.right"
        case .tasks: "checklist"
        case .ports: "network"
        case .wire: "arrow.left.arrow.right"
        case .checks: "checkmark.circle"
        }
    }

    public static let fallback: InspectorTab = .changes

    public static func available(
        for pullRequest: PullRequest?,
        hasTasks: Bool = false,
        hasSideConversation: Bool = false,
        hasGatewayTraffic: Bool = false,
        hasVisualChecks: Bool = false,
        hasPort: Bool = false
    ) -> [InspectorTab] {
        allCases.filter { tab in
            switch tab {
            case .allFiles, .changes: true
            case .visual: hasVisualChecks
            case .side: hasSideConversation
            case .tasks: hasTasks
            case .ports: hasPort
            case .wire: hasGatewayTraffic
            case .checks: hasChecks(pullRequest)
            }
        }
    }

    public var readsTheDiff: Bool { self == .allFiles || self == .changes }

    public static func hasChecks(_ pullRequest: PullRequest?) -> Bool {
        guard let pullRequest else { return false }
        return pullRequest.checks != .none
    }

    public static func resolve(_ selected: InspectorTab, available: [InspectorTab]) -> InspectorTab {
        if available.contains(selected) { return selected }
        return available.contains(fallback) ? fallback : (available.first ?? fallback)
    }
}
