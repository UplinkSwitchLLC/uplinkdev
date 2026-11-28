import Foundation

public enum PiPermission {
    public static let toolName = "PiExtension"

    public static func requestID(_ request: PiUIRequest, connectionID: UUID) -> String {
        "\(AgentKind.pi.rawValue):\(connectionID.uuidString):\(request.key)"
    }

    public static func asks(_ request: PiUIRequest) -> Bool {
        switch request.method {
        case "confirm": true
        case "select": request.options.count == 2
        default: false
        }
    }

    public static func ask(for request: PiUIRequest, connectionID: UUID = UUID()) -> PermissionAsk {
        let summary = request.message.isEmpty ? request.title : request.message
        let input = JSONValue.object(omittingNil: [
            "title": .string(request.title),
            "message": request.message.isEmpty ? nil : .string(request.message),
            "options": request.options.isEmpty ? nil : .array(request.options.map(JSONValue.string)),
        ])
        let ask = PermissionAsk(
            requestID: requestID(request, connectionID: connectionID),
            toolName: toolName,
            displayName: request.title.isEmpty ? "Pi extension" : request.title,
            toolUseID: "pi-ui-\(request.key)",
            input: input,
            summary: summary,
            reasonType: "permissionPromptTool",
            suppressesAlwaysAllow: true
        )
        return ask.with(raw: ACPPermission.envelope(for: ask, kind: .pi))
    }

    public static func reply(to request: PiUIRequest, decision: PermissionDecision) -> [String: JSONValue] {
        switch request.method {
        case "confirm":
            return ["confirmed": .bool(decision.isAllow)]
        case "select" where request.options.count == 2:
            return ["value": .string(decision.isAllow ? request.options[0] : request.options[1])]
        default:
            return cancelled
        }
    }

    public static let cancelled: [String: JSONValue] = ["cancelled": .bool(true)]
}
