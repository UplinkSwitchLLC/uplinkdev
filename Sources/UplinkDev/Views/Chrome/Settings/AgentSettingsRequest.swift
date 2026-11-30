import Core
import Foundation

enum AgentSettingsRequest {
    static let name = Notification.Name("com.uplinkswitch.uplinkdev.settings.agent")

    @MainActor private static var pending: AgentKind?

    @MainActor
    static func post(_ kind: AgentKind) {
        pending = kind
        SettingsTabRequest.post(.agents)
        NotificationCenter.default.post(name: name, object: nil, userInfo: ["agent": kind.rawValue])
    }

    @MainActor
    static func takePending() -> AgentKind? {
        defer { pending = nil }
        return pending
    }

    static func kind(in notification: Notification) -> AgentKind? {
        (notification.userInfo?["agent"] as? String).flatMap(AgentKind.init(rawValue:))
    }
}
