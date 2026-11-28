import Foundation

public enum NativePermission {
    public static func ask(for call: NativeToolCall, input: JSONValue) -> PermissionAsk {
        let name = call.kind?.transcriptName ?? call.name
        let rule = PermissionRule(toolName: name, ruleContent: ruleContent(for: call, input: input))
        let ask = PermissionAsk(
            requestID: "native:\(call.callKey):\(UUID().uuidString)",
            toolName: name,
            displayName: call.name,
            toolUseID: call.callKey,
            input: input,
            summary: summary(for: call, input: input),
            reasonType: "permissionPromptTool",
            blockedPath: input["file_path"]?.stringValue,
            suggestions: [PermissionSuggestion(
                type: "addRules",
                behavior: "allow",
                destination: PermissionDestination.session.rawValue,
                rules: [rule],
                raw: .object([:])
            )]
        )
        return ask.with(raw: ACPPermission.envelope(for: ask, kind: .native))
    }

    static func ruleContent(for call: NativeToolCall, input: JSONValue) -> String? {
        if let command = input["command"]?.stringValue, !command.isEmpty { return command }
        if let path = input["file_path"]?.stringValue, !path.isEmpty { return path }
        return nil
    }

    static func summary(for call: NativeToolCall, input: JSONValue) -> String {
        switch call.kind {
        case .shellExec?: "Run \(input["command"]?.stringValue ?? "a command")"
        case .deleteFile?: "Delete \(input["file_path"]?.stringValue ?? "a file")"
        case .editFile?, .writeFile?: "Change \(input["file_path"]?.stringValue ?? "a file")"
        case .bridge(let name)?: "Call the workspace bridge tool \(name)"
        case .hub(let name)?: "Call the MCP tool \(name)"
        case .readFile?, .glob?, .grep?, nil: call.name
        }
    }
}
