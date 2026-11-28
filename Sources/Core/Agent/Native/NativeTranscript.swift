import Foundation

public struct NativeTranscript: Sendable {
    public static let callKey = "nativeCall"
    public static let promptSubtype = "native_prompt"
    public static let compactionSubtype = "native_compaction"

    public let conversationKey: String
    public let model: String
    public let cwd: String

    public init(conversationKey: String, model: String, cwd: String) {
        self.conversationKey = conversationKey
        self.model = model
        self.cwd = cwd
    }

    public func initialized(permissionMode: PermissionMode) -> AgentEvent {
        let context = ACPTranslation.Context(
            agentKind: .native, model: model, cwd: cwd, permissionMode: permissionMode.cliValue
        )
        return .initialized(AgentInit(
            sessionID: conversationKey,
            cwd: cwd,
            model: model,
            permissionMode: permissionMode.cliValue,
            agentKind: .native,
            raw: ACPTranslation.initLine(sessionID: conversationKey, context: context)
        ))
    }

    public func prompt(_ text: String) -> AgentEvent {
        .unknown(line([
            "type": .string("system"),
            "subtype": .string(Self.promptSubtype),
            "session_id": .string(conversationKey),
            "text": .string(text),
        ]))
    }

    public func compaction(_ summary: String) -> AgentEvent {
        .unknown(line([
            "type": .string("system"),
            "subtype": .string(Self.compactionSubtype),
            "session_id": .string(conversationKey),
            "summary": .string(summary),
        ]))
    }

    public func text(_ text: String, messageKey: String, usage: AgentUsage) -> AgentEvent {
        .assistantText(AgentTextBlock(
            text: text,
            raw: assistant([.object(["type": .string("text"), "text": .string(text)])], messageKey: messageKey, usage: usage),
            messageID: messageKey,
            model: model,
            usage: usage,
            sessionID: conversationKey
        ))
    }

    public func thinking(_ text: String, signature: String?, messageKey: String, usage: AgentUsage) -> AgentEvent {
        var block: [String: JSONValue] = ["type": .string("thinking"), "thinking": .string(text)]
        if let signature { block["signature"] = .string(signature) }
        return .thinking(AgentTextBlock(
            text: text,
            raw: assistant([.object(block)], messageKey: messageKey, usage: usage),
            signature: signature ?? "",
            messageID: messageKey,
            model: model,
            usage: usage,
            sessionID: conversationKey
        ))
    }

    public func redactedThinking(_ data: String, messageKey: String, usage: AgentUsage) -> AgentEvent {
        .unknown(assistant(
            [.object(["type": .string("redacted_thinking"), "data": .string(data)])], messageKey: messageKey, usage: usage
        ))
    }

    public func toolUse(_ call: NativeToolCall, input: JSONValue, messageKey: String, usage: AgentUsage) -> AgentEvent {
        let name = call.kind?.transcriptName ?? call.name
        var members = input.objectValue ?? [:]
        members[Self.callKey] = .object(["name": .string(call.name), "arguments": .string(call.arguments)])
        let carried = JSONValue.object(members)
        let block = JSONValue.object([
            "type": .string("tool_use"),
            "id": .string(call.callKey),
            "name": .string(name),
            "input": carried,
        ])
        return .toolUse(AgentToolUse(
            id: call.callKey,
            name: name,
            input: carried,
            raw: assistant([block], messageKey: messageKey, usage: usage),
            messageID: messageKey,
            sessionID: conversationKey
        ))
    }

    public func toolResult(_ callKey: String, outcome: NativeToolOutcome) -> AgentEvent {
        .toolResult(AgentToolResult(
            toolUseID: callKey,
            text: outcome.text,
            isError: outcome.isError,
            refusal: outcome.refusal,
            raw: ACPTranslation.toolResultLine(
                toolUseID: callKey,
                text: outcome.text,
                isError: outcome.isError,
                refusalKind: outcome.refusal.map(Self.protocolKind),
                sessionID: conversationKey
            ),
            sessionID: conversationKey
        ))
    }

    public func result(
        usage: AgentUsage, rounds: Int, durationMS: Int, summary: String, subtype: String, isError: Bool, stopReason: String?
    ) -> AgentEvent {
        var members: [String: JSONValue] = [
            "type": .string("result"),
            "subtype": .string(subtype),
            "is_error": .bool(isError),
            "result": .string(summary),
            "duration_ms": .integer(durationMS),
            "num_turns": .integer(rounds),
            "session_id": .string(conversationKey),
            "total_cost_usd": .number(usage.costUSD),
            "usage": ACPTranslation.encode(usage),
        ]
        if let stopReason { members["stop_reason"] = .string(stopReason) }
        return .result(AgentResult(
            usage: usage,
            summary: summary,
            isError: isError,
            subtype: subtype,
            durationMS: durationMS,
            numTurns: rounds,
            stopReason: stopReason,
            raw: line(members),
            sessionID: conversationKey
        ))
    }

    static func protocolKind(_ refusal: ToolRefusal) -> String {
        switch refusal {
        case .denied: "user-rejected"
        case .stopped: "interrupted"
        case .hookRefused, .notRun: "not-run"
        }
    }

    private func assistant(_ blocks: [JSONValue], messageKey: String, usage: AgentUsage) -> Data {
        ACPTranslation.assistantLine(
            blocks: blocks, messageID: messageKey, model: model, usage: usage, sessionID: conversationKey
        )
    }

    private func line(_ members: [String: JSONValue]) -> Data {
        Data(JSONValue.object(members).compactJSON.utf8)
    }
}
