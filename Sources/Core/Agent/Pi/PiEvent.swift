import Foundation

public struct PiUsage: Sendable, Hashable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    public var reasoning: Int
    public var totalTokens: Int
    public var cost: Double

    public init(
        input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0,
        reasoning: Int = 0, totalTokens: Int = 0, cost: Double = 0
    ) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.totalTokens = totalTokens
        self.cost = cost
    }

    public static let zero = PiUsage()

    public static func decode(_ json: JSONValue?) -> PiUsage {
        guard let json else { return .zero }
        return PiUsage(
            input: json["input"]?.intValue ?? 0,
            output: json["output"]?.intValue ?? 0,
            cacheRead: json["cacheRead"]?.intValue ?? 0,
            cacheWrite: json["cacheWrite"]?.intValue ?? 0,
            reasoning: json["reasoning"]?.intValue ?? 0,
            totalTokens: json["totalTokens"]?.intValue ?? 0,
            cost: json["cost"]?["total"]?.doubleValue ?? 0
        )
    }

    public static func += (lhs: inout PiUsage, rhs: PiUsage) {
        lhs.input += rhs.input
        lhs.output += rhs.output
        lhs.cacheRead += rhs.cacheRead
        lhs.cacheWrite += rhs.cacheWrite
        lhs.reasoning += rhs.reasoning
        lhs.totalTokens += rhs.totalTokens
        lhs.cost += rhs.cost
    }
}

public struct PiToolCall: Sendable, Hashable {
    public let callKey: String
    public let name: String
    public let arguments: JSONValue

    public init(callKey: String, name: String, arguments: JSONValue) {
        self.callKey = callKey
        self.name = name
        self.arguments = arguments
    }

    static func decode(_ json: JSONValue?) -> PiToolCall? {
        guard let json, let key = json["id"]?.stringValue, let name = json["name"]?.stringValue else { return nil }
        return PiToolCall(callKey: key, name: name, arguments: json["arguments"] ?? .object([:]))
    }
}

public struct PiMessage: Sendable, Hashable {
    public let role: String
    public let text: String
    public let thinking: String
    public let toolCalls: [PiToolCall]
    public let stopReason: String
    public let errorMessage: String
    public let model: String
    public let usage: PiUsage
    public let raw: JSONValue

    public var isAssistant: Bool { role == "assistant" }

    public static func decode(_ json: JSONValue?) -> PiMessage {
        let json = json ?? .object([:])
        let blocks = json["content"]?.arrayValue ?? []
        let plain = json["content"]?.stringValue ?? ""
        let texts = blocks.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }
        let thoughts = blocks.filter { $0["type"]?.stringValue == "thinking" }.compactMap { $0["thinking"]?.stringValue }
        return PiMessage(
            role: json["role"]?.stringValue ?? "",
            text: plain + texts.joined(),
            thinking: thoughts.joined(),
            toolCalls: blocks.filter { $0["type"]?.stringValue == "toolCall" }.compactMap(PiToolCall.decode),
            stopReason: json["stopReason"]?.stringValue ?? "",
            errorMessage: json["errorMessage"]?.stringValue ?? "",
            model: json["responseModel"]?.stringValue ?? json["model"]?.stringValue ?? "",
            usage: PiUsage.decode(json["usage"]),
            raw: json
        )
    }
}

public enum PiStreamUpdate: Sendable, Hashable {
    case start
    case textStart(index: Int)
    case textDelta(index: Int, delta: String)
    case textEnd(index: Int, content: String)
    case thinkingStart(index: Int)
    case thinkingDelta(index: Int, delta: String)
    case thinkingEnd(index: Int, content: String)
    case toolCallStart(index: Int, callKey: String, toolName: String)
    case toolCallDelta(index: Int, delta: String)
    case toolCallEnd(index: Int, call: PiToolCall?)
    case done(reason: String)
    case error(reason: String, message: String)
    case other(String)

    static func decode(_ json: JSONValue?) -> PiStreamUpdate {
        let json = json ?? .object([:])
        let index = json["contentIndex"]?.intValue ?? 0
        let delta = json["delta"]?.stringValue ?? ""
        let content = json["content"]?.stringValue ?? ""
        let type = json["type"]?.stringValue ?? ""
        switch type {
        case "start": return .start
        case "text_start": return .textStart(index: index)
        case "text_delta": return .textDelta(index: index, delta: delta)
        case "text_end": return .textEnd(index: index, content: content)
        case "thinking_start": return .thinkingStart(index: index)
        case "thinking_delta": return .thinkingDelta(index: index, delta: delta)
        case "thinking_end": return .thinkingEnd(index: index, content: content)
        case "toolcall_start":
            return .toolCallStart(
                index: index, callKey: json["id"]?.stringValue ?? "", toolName: json["toolName"]?.stringValue ?? ""
            )
        case "toolcall_delta": return .toolCallDelta(index: index, delta: delta)
        case "toolcall_end": return .toolCallEnd(index: index, call: PiToolCall.decode(json["toolCall"]))
        case "done": return .done(reason: json["reason"]?.stringValue ?? "")
        case "error":
            let error = json["error"]
            let message = error?.stringValue ?? error?["errorMessage"]?.stringValue ?? ""
            return .error(reason: json["reason"]?.stringValue ?? "", message: message)
        default: return .other(type)
        }
    }
}

public struct PiToolExecution: Sendable, Hashable {
    public let callKey: String
    public let toolName: String
    public let arguments: JSONValue
    public let result: JSONValue
    public let isError: Bool

    public var resultText: String {
        let texts = (result["content"]?.arrayValue ?? [])
            .filter { $0["type"]?.stringValue == "text" }
            .compactMap { $0["text"]?.stringValue }
        if !texts.isEmpty { return texts.joined(separator: "\n") }
        return result.stringValue ?? ""
    }

    public var hasImages: Bool {
        (result["content"]?.arrayValue ?? []).contains { $0["type"]?.stringValue == "image" }
    }

    static func decode(_ json: JSONValue, resultKey: String) -> PiToolExecution {
        PiToolExecution(
            callKey: json["toolCallId"]?.stringValue ?? "",
            toolName: json["toolName"]?.stringValue ?? "",
            arguments: json["args"] ?? .object([:]),
            result: json[resultKey] ?? .null,
            isError: json["isError"]?.boolValue ?? false
        )
    }
}

public struct PiCompaction: Sendable, Hashable {
    public let reason: String
    public let summary: String
    public let tokensBefore: Int
    public let estimatedTokensAfter: Int
    public let usage: PiUsage
    public let aborted: Bool
    public let willRetry: Bool
    public let errorMessage: String
    public let succeeded: Bool

    public init(
        reason: String, summary: String = "", tokensBefore: Int = 0, estimatedTokensAfter: Int = 0,
        usage: PiUsage = .zero, aborted: Bool = false, willRetry: Bool = false, errorMessage: String = "",
        succeeded: Bool
    ) {
        self.reason = reason
        self.summary = summary
        self.tokensBefore = tokensBefore
        self.estimatedTokensAfter = estimatedTokensAfter
        self.usage = usage
        self.aborted = aborted
        self.willRetry = willRetry
        self.errorMessage = errorMessage
        self.succeeded = succeeded
    }

    public static func decode(result: JSONValue?, reason: String) -> PiCompaction {
        PiCompaction(
            reason: reason,
            summary: result?["summary"]?.stringValue ?? "",
            tokensBefore: result?["tokensBefore"]?.intValue ?? 0,
            estimatedTokensAfter: result?["estimatedTokensAfter"]?.intValue ?? 0,
            usage: PiUsage.decode(result?["usage"]),
            succeeded: result != nil
        )
    }

    static func decodeEnd(_ json: JSONValue) -> PiCompaction {
        let reason = json["reason"]?.stringValue ?? ""
        let base = decode(result: json["result"], reason: reason)
        return PiCompaction(
            reason: reason,
            summary: base.summary,
            tokensBefore: base.tokensBefore,
            estimatedTokensAfter: base.estimatedTokensAfter,
            usage: base.usage,
            aborted: json["aborted"]?.boolValue ?? false,
            willRetry: json["willRetry"]?.boolValue ?? false,
            errorMessage: json["errorMessage"]?.stringValue ?? "",
            succeeded: base.succeeded
        )
    }
}

public struct PiUIRequest: Sendable, Hashable {
    public let key: String
    public let method: String
    public let title: String
    public let message: String
    public let options: [String]
    public let notifyType: String
    public let timeoutMS: Int?
    public let raw: JSONValue

    public static let dialogMethods: Set<String> = ["select", "confirm", "input", "editor"]
    public static let fireAndForgetMethods: Set<String> = ["notify", "setStatus", "setWidget", "setTitle", "set_editor_text"]

    public var expectsReply: Bool { !Self.fireAndForgetMethods.contains(method) }

    static func decode(_ json: JSONValue) -> PiUIRequest {
        PiUIRequest(
            key: json["id"]?.stringValue ?? "",
            method: json["method"]?.stringValue ?? "",
            title: json["title"]?.stringValue ?? "",
            message: json["message"]?.stringValue ?? "",
            options: json["options"]?.stringArray ?? [],
            notifyType: json["notifyType"]?.stringValue ?? "info",
            timeoutMS: json["timeout"]?.intValue,
            raw: json
        )
    }
}

public struct PiResponse: Sendable, Hashable {
    public let key: String?
    public let command: String
    public let success: Bool
    public let data: JSONValue
    public let error: String
}

public enum PiEvent: Sendable, Hashable {
    case agentStart
    case agentEnd(willRetry: Bool)
    case agentSettled(aborted: Bool)
    case turnStart
    case turnEnd(PiMessage)
    case messageStart(PiMessage)
    case messageUpdate(PiStreamUpdate, usage: PiUsage)
    case messageEnd(PiMessage)
    case toolStarted(PiToolExecution)
    case toolUpdated(PiToolExecution)
    case toolFinished(PiToolExecution)
    case queueUpdate(steering: [String], followUp: [String])
    case entryAppended(JSONValue)
    case sessionInfoChanged(name: String?)
    case thinkingLevelChanged(String)
    case compactionStart(reason: String)
    case compactionEnd(PiCompaction)
    case autoRetryStart(attempt: Int, maxAttempts: Int, delayMS: Int, errorMessage: String)
    case autoRetryEnd(success: Bool, attempt: Int, finalError: String)
    case summarizationRetryScheduled(attempt: Int, maxAttempts: Int, delayMS: Int, errorMessage: String)
    case summarizationRetryStarted(source: String, reason: String)
    case summarizationRetryFinished
    case bashOutput(commandKey: String?, delta: String)
    case extensionError(path: String, event: String, error: String)
    case extensionUI(PiUIRequest)
    case closed(reason: String)
    case unknown(type: String, raw: JSONValue)

    static func decode(_ json: JSONValue) -> PiEvent {
        let type = json["type"]?.stringValue ?? ""
        switch type {
        case "agent_start": return .agentStart
        case "agent_end": return .agentEnd(willRetry: json["willRetry"]?.boolValue ?? false)
        case "agent_settled": return .agentSettled(aborted: json["aborted"]?.boolValue ?? false)
        case "turn_start": return .turnStart
        case "turn_end": return .turnEnd(PiMessage.decode(json["message"]))
        case "message_start": return .messageStart(PiMessage.decode(json["message"]))
        case "message_update":
            return .messageUpdate(PiStreamUpdate.decode(json["assistantMessageEvent"]), usage: PiUsage.decode(json["usage"]))
        case "message_end": return .messageEnd(PiMessage.decode(json["message"]))
        case "tool_execution_start": return .toolStarted(PiToolExecution.decode(json, resultKey: "result"))
        case "tool_execution_update": return .toolUpdated(PiToolExecution.decode(json, resultKey: "partialResult"))
        case "tool_execution_end": return .toolFinished(PiToolExecution.decode(json, resultKey: "result"))
        case "queue_update":
            return .queueUpdate(steering: json["steering"]?.stringArray ?? [], followUp: json["followUp"]?.stringArray ?? [])
        case "entry_appended": return .entryAppended(json["entry"] ?? .null)
        case "session_info_changed": return .sessionInfoChanged(name: json["name"]?.stringValue)
        case "thinking_level_changed": return .thinkingLevelChanged(json["level"]?.stringValue ?? "")
        case "compaction_start": return .compactionStart(reason: json["reason"]?.stringValue ?? "")
        case "compaction_end": return .compactionEnd(PiCompaction.decodeEnd(json))
        case "auto_retry_start":
            return .autoRetryStart(
                attempt: json["attempt"]?.intValue ?? 0, maxAttempts: json["maxAttempts"]?.intValue ?? 0,
                delayMS: json["delayMs"]?.intValue ?? 0, errorMessage: json["errorMessage"]?.stringValue ?? ""
            )
        case "auto_retry_end":
            return .autoRetryEnd(
                success: json["success"]?.boolValue ?? false, attempt: json["attempt"]?.intValue ?? 0,
                finalError: json["finalError"]?.stringValue ?? ""
            )
        case "summarization_retry_scheduled":
            return .summarizationRetryScheduled(
                attempt: json["attempt"]?.intValue ?? 0, maxAttempts: json["maxAttempts"]?.intValue ?? 0,
                delayMS: json["delayMs"]?.intValue ?? 0, errorMessage: json["errorMessage"]?.stringValue ?? ""
            )
        case "summarization_retry_attempt_start":
            return .summarizationRetryStarted(
                source: json["source"]?.stringValue ?? "", reason: json["reason"]?.stringValue ?? ""
            )
        case "summarization_retry_finished": return .summarizationRetryFinished
        case "bash_execution_update":
            return .bashOutput(commandKey: json["id"]?.stringValue, delta: json["delta"]?.stringValue ?? "")
        case "extension_error":
            return .extensionError(
                path: json["extensionPath"]?.stringValue ?? "", event: json["event"]?.stringValue ?? "",
                error: json["error"]?.stringValue ?? ""
            )
        case "extension_ui_request": return .extensionUI(PiUIRequest.decode(json))
        default: return .unknown(type: type, raw: json)
        }
    }
}

public enum PiFrame: Sendable, Hashable {
    case response(PiResponse)
    case event(PiEvent)

    public static func decode(line: String) -> PiFrame? {
        var trimmed = Substring(line)
        if trimmed.hasSuffix("\r") { trimmed = trimmed.dropLast() }
        guard let json = JSONValue.parse(Data(trimmed.utf8)), json.objectValue != nil,
              let type = json["type"]?.stringValue else { return nil }
        guard type == "response" else { return .event(PiEvent.decode(json)) }
        return .response(PiResponse(
            key: json["id"]?.stringValue,
            command: json["command"]?.stringValue ?? "",
            success: json["success"]?.boolValue ?? false,
            data: json["data"] ?? .null,
            error: json["error"]?.stringValue ?? ""
        ))
    }
}
