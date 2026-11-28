import Foundation

public enum ACPInlineConfiguration {
    public static let patternTools = ["edit", "bash"]
    public static let plainTools = ["webfetch"]

    public static func permission(for mode: PermissionMode, asksEveryCall: Bool) -> GatewayJSON? {
        let asksForEdits: Bool
        if asksEveryCall {
            asksForEdits = true
        } else {
            switch mode {
            case .bypassPermissions: return nil
            case .plan: asksForEdits = true
            case .acceptEdits, .auto, .autoReview: asksForEdits = false
            }
        }
        let patterns = patternTools.filter { asksForEdits || $0 != "edit" }
        return .object(
            patterns.map { GatewayJSONField($0, .fields(["*": .string("ask")])) }
                + plainTools.map { GatewayJSONField($0, .string("ask")) }
        )
    }

    public static func content(gateway: GatewayLaunch?, permission: GatewayJSON?) -> String? {
        var inline = gateway.flatMap { GatewayJSON.parse($0.inlineConfiguration) } ?? .object([])
        if let permission { inline = inline.setting("permission", to: permission) }
        guard let members = inline.members, !members.isEmpty else { return nil }
        return inline.text
    }
}
