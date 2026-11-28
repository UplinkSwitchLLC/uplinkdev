import Foundation

public struct PiTranslation: Sendable {
    public struct Context: Sendable, Hashable {
        public var model: String
        public var cwd: String
        public var permissionMode: String
        public var contextWindow: Int

        public init(model: String = "", cwd: String = "", permissionMode: String = "", contextWindow: Int = 0) {
            self.model = model
            self.cwd = cwd
            self.permissionMode = permissionMode
            self.contextWindow = contextWindow
        }

        var acp: ACPTranslation.Context {
            ACPTranslation.Context(agentKind: .pi, model: model, cwd: cwd, permissionMode: permissionMode)
        }
    }

    public static let compactToolName = "Compact"

    public var context: Context
    public private(set) var sessionID = ""
    public private(set) var usage = PiUsage.zero

    private var text = ""
    private var thought = ""
    private var textMessageID = ""
    private var thoughtMessageID = ""
    private var emittedCalls: Set<String> = []
    private var finishedCalls: Set<String> = []
    private var lastStopReason = ""
    private var lastError = ""
    private var compactions = 0
    private var openCompaction: String?
    private var streamedMessage = false

    public init(context: Context) {
        self.context = context
    }

    public static func toolName(_ name: String) -> String {
        switch name {
        case "read": "Read"
        case "bash": "Bash"
        case "edit": "Edit"
        case "write": "Write"
        case "grep": "Grep"
        case "find": "Glob"
        case "ls": "LS"
        default: name
        }
    }

    public static func tool(name: String, arguments: JSONValue, cwd: String) -> (name: String, input: JSONValue) {
        let args = arguments.objectValue ?? [:]
        let path = args["path"]?.stringValue.map { absolute($0, cwd: cwd) }
        switch name {
        case "read":
            return ("Read", .object(omittingNil: [
                "file_path": path.map(JSONValue.string), "offset": args["offset"], "limit": args["limit"],
            ]))
        case "bash":
            return ("Bash", .object(omittingNil: ["command": args["command"], "timeout": args["timeout"]]))
        case "write":
            return ("Write", .object(omittingNil: ["file_path": path.map(JSONValue.string), "content": args["content"]]))
        case "edit":
            let edits = (args["edits"]?.arrayValue ?? []).map { edit in
                JSONValue.object([
                    "old_string": edit["oldText"] ?? .string(""),
                    "new_string": edit["newText"] ?? .string(""),
                ])
            }
            if edits.count == 1 {
                return ("Edit", .object(omittingNil: [
                    "file_path": path.map(JSONValue.string),
                    "old_string": edits[0]["old_string"],
                    "new_string": edits[0]["new_string"],
                ]))
            }
            return ("MultiEdit", .object(omittingNil: ["file_path": path.map(JSONValue.string), "edits": .array(edits)]))
        case "grep":
            return ("Grep", .object(omittingNil: [
                "pattern": args["pattern"], "path": path.map(JSONValue.string), "glob": args["glob"],
                "-i": args["ignoreCase"], "-C": args["context"], "head_limit": args["limit"],
            ]))
        case "find":
            return ("Glob", .object(omittingNil: [
                "pattern": args["pattern"], "path": path.map(JSONValue.string), "limit": args["limit"],
            ]))
        case "ls":
            return ("LS", .object(omittingNil: ["path": .string(path ?? cwd), "limit": args["limit"]]))
        default:
            return (name, arguments.objectValue == nil ? .object([:]) : arguments)
        }
    }

    static func absolute(_ path: String, cwd: String) -> String {
        guard !path.hasPrefix("/"), !cwd.isEmpty else { return path }
        return ((cwd as NSString).appendingPathComponent(path) as NSString).standardizingPath
    }

    public mutating func sessionReady(sessionID: String) -> [AgentEvent] {
        self.sessionID = sessionID
        let acp = context.acp
        return [.initialized(AgentInit(
            sessionID: sessionID,
            cwd: context.cwd,
            model: context.model,
            permissionMode: context.permissionMode,
            agentKind: .pi,
            raw: ACPTranslation.initLine(sessionID: sessionID, context: acp)
        ))]
    }

    public mutating func beginTurn() {
        usage = .zero
        lastStopReason = ""
        lastError = ""
    }

    public mutating func translate(_ event: PiEvent) -> [AgentEvent] {
        switch event {
        case .messageUpdate(let update, _):
            return streamEvents(update)

        case .messageEnd(let message):
            guard message.isAssistant else { return [] }
            usage += message.usage
            lastStopReason = message.stopReason
            if !message.errorMessage.isEmpty { lastError = message.errorMessage }
            if !message.model.isEmpty { context.model = message.model }
            var events: [AgentEvent] = []
            if !streamedMessage {
                if !message.thinking.isEmpty { thought = message.thinking; thoughtMessageID = UUID().uuidString }
                if !message.text.isEmpty { text = message.text; textMessageID = UUID().uuidString }
            }
            events += flushOpenBlocks()
            for call in message.toolCalls { events += toolUse(call) }
            streamedMessage = false
            return events

        case .messageStart(let message):
            if message.isAssistant { streamedMessage = false }
            return []

        case .toolStarted(let execution):
            return toolUse(PiToolCall(callKey: execution.callKey, name: execution.toolName, arguments: execution.arguments))

        case .toolFinished(let execution):
            return toolResult(execution)

        case .agentSettled(let aborted):
            var events = flushOpenBlocks()
            events.append(.result(result(aborted: aborted)))
            emittedCalls.removeAll()
            finishedCalls.removeAll()
            return events

        case .compactionStart(let reason):
            guard reason != "manual" else { return [] }
            return [.status("compacting")] + startCompaction(reason: reason)

        case .compactionEnd(let compaction):
            guard compaction.reason != "manual" else { return [] }
            return finishCompaction(compaction)

        case .autoRetryStart(let attempt, let maxAttempts, let delayMS, let message):
            return [.retrying(AgentRetry(
                attempt: attempt, maxAttempts: maxAttempts, delay: TimeInterval(delayMS) / 1000,
                status: nil, category: message.isEmpty ? nil : message, sessionID: sessionID
            ))]

        case .closed(let reason):
            return finishInterruptedTurn() + [.error(AgentError(
                message: reason, raw: ACPTranslation.errorLine(message: reason, kind: .pi)
            ))]

        case .agentStart, .agentEnd, .turnStart, .turnEnd, .toolUpdated, .queueUpdate,
             .entryAppended, .sessionInfoChanged, .thinkingLevelChanged, .autoRetryEnd,
             .summarizationRetryScheduled, .summarizationRetryStarted, .summarizationRetryFinished,
             .bashOutput, .extensionError, .extensionUI, .unknown:
            return []
        }
    }

    public mutating func finishInterruptedTurn() -> [AgentEvent] {
        let events = flushOpenBlocks()
        emittedCalls.removeAll()
        finishedCalls.removeAll()
        return events
    }

    public mutating func startCompaction(reason: String) -> [AgentEvent] {
        compactions += 1
        let key = "pi-compaction-\(compactions)-\(UUID().uuidString)"
        openCompaction = key
        let input = JSONValue.object(["reason": .string(reason)])
        return [.toolUse(AgentToolUse(
            id: key, name: Self.compactToolName, input: input,
            raw: ACPTranslation.assistantLine(
                blocks: [.object([
                    "type": .string("tool_use"), "id": .string(key),
                    "name": .string(Self.compactToolName), "input": input,
                ])],
                messageID: key, model: context.model, usage: .zero, sessionID: sessionID
            ),
            messageID: key, sessionID: sessionID
        ))]
    }

    public mutating func finishCompaction(_ compaction: PiCompaction) -> [AgentEvent] {
        guard let key = openCompaction else { return [] }
        openCompaction = nil
        let isError = !compaction.succeeded
        let sentence = Self.compactionSentence(compaction)
        return [.toolResult(AgentToolResult(
            toolUseID: key, text: sentence, isError: isError,
            raw: ACPTranslation.toolResultLine(
                toolUseID: key, text: sentence, isError: isError, refusalKind: nil, sessionID: sessionID
            ),
            sessionID: sessionID
        ))]
    }

    public static func compactionSentence(_ compaction: PiCompaction) -> String {
        if compaction.succeeded {
            let before = compaction.tokensBefore
            let after = compaction.estimatedTokensAfter
            return "Compacted the conversation from \(before) tokens to about \(after)."
        }
        if compaction.aborted { return "Compaction was stopped." }
        return compaction.errorMessage.isEmpty ? "Compaction failed." : "Compaction failed: \(compaction.errorMessage)"
    }

    public func usageResult(_ usage: PiUsage, summary: String = "", isError: Bool = false) -> AgentResult {
        let agentUsage = agentUsage(usage)
        let subtype = isError ? "error_during_execution" : "success"
        return AgentResult(
            usage: agentUsage, summary: summary, isError: isError, subtype: subtype, numTurns: 1,
            stopReason: isError ? "error" : "end_turn",
            raw: Self.resultLine(
                subtype: subtype, isError: isError, summary: summary, usage: agentUsage,
                model: context.model, sessionID: sessionID
            ),
            sessionID: sessionID
        )
    }

    private mutating func streamEvents(_ update: PiStreamUpdate) -> [AgentEvent] {
        switch update {
        case .textDelta(_, let delta):
            guard !delta.isEmpty else { return [] }
            var events = flushThought()
            if text.isEmpty { textMessageID = UUID().uuidString }
            text += delta
            events.append(.streamDelta(.text(delta)))
            return events

        case .textEnd(_, let content):
            if text.isEmpty { textMessageID = UUID().uuidString }
            if !content.isEmpty { text = content }
            return flushText()

        case .thinkingDelta(_, let delta):
            guard !delta.isEmpty else { return [] }
            if thought.isEmpty { thoughtMessageID = UUID().uuidString }
            thought += delta
            return [.streamDelta(.thinking(delta))]

        case .thinkingEnd(_, let content):
            if thought.isEmpty { thoughtMessageID = UUID().uuidString }
            if !content.isEmpty { thought = content }
            return flushThought()

        case .toolCallStart(_, _, let toolName):
            return flushOpenBlocks() + [.streamDelta(.toolName(Self.toolName(toolName)))]

        case .toolCallDelta(_, let delta):
            return delta.isEmpty ? [] : [.streamDelta(.toolInput(delta))]

        case .toolCallEnd(_, let call):
            guard let call else { return [.streamDelta(.blockFinished)] }
            return flushOpenBlocks() + toolUse(call)

        case .start, .textStart, .thinkingStart, .done, .error, .other:
            return []
        }
    }

    private mutating func toolUse(_ call: PiToolCall) -> [AgentEvent] {
        guard !call.callKey.isEmpty, !emittedCalls.contains(call.callKey) else { return [] }
        emittedCalls.insert(call.callKey)
        let mapped = Self.tool(name: call.name, arguments: call.arguments, cwd: context.cwd)
        let block = JSONValue.object([
            "type": .string("tool_use"),
            "id": .string(call.callKey),
            "name": .string(mapped.name),
            "input": mapped.input,
        ])
        return [.toolUse(AgentToolUse(
            id: call.callKey,
            name: mapped.name,
            input: mapped.input,
            raw: ACPTranslation.assistantLine(
                blocks: [block], messageID: call.callKey, model: context.model,
                usage: agentUsage(usage), sessionID: sessionID
            ),
            messageID: call.callKey,
            sessionID: sessionID
        ))]
    }

    private mutating func toolResult(_ execution: PiToolExecution) -> [AgentEvent] {
        guard !execution.callKey.isEmpty, !finishedCalls.contains(execution.callKey) else { return [] }
        var events = toolUse(PiToolCall(
            callKey: execution.callKey, name: execution.toolName, arguments: execution.arguments
        ))
        finishedCalls.insert(execution.callKey)
        let text = execution.resultText
        events.append(.toolResult(AgentToolResult(
            toolUseID: execution.callKey,
            text: text,
            isError: execution.isError,
            hasImages: execution.hasImages,
            raw: ACPTranslation.toolResultLine(
                toolUseID: execution.callKey, text: text, isError: execution.isError,
                refusalKind: nil, sessionID: sessionID
            ),
            sessionID: sessionID
        )))
        return events
    }

    private mutating func flushOpenBlocks() -> [AgentEvent] {
        flushThought() + flushText()
    }

    private mutating func flushText() -> [AgentEvent] {
        let finished = text
        text = ""
        guard !finished.isEmpty else { return [] }
        streamedMessage = true
        let messageID = textMessageID
        textMessageID = ""
        let used = agentUsage(usage)
        return [.assistantText(AgentTextBlock(
            text: finished,
            raw: ACPTranslation.assistantLine(
                blocks: [.object(["type": .string("text"), "text": .string(finished)])],
                messageID: messageID, model: context.model, usage: used, sessionID: sessionID
            ),
            messageID: messageID, model: context.model, usage: used, sessionID: sessionID
        ))]
    }

    private mutating func flushThought() -> [AgentEvent] {
        let finished = thought
        thought = ""
        guard !finished.isEmpty else { return [] }
        streamedMessage = true
        let messageID = thoughtMessageID
        thoughtMessageID = ""
        let used = agentUsage(usage)
        return [.thinking(AgentTextBlock(
            text: finished,
            raw: ACPTranslation.assistantLine(
                blocks: [.object(["type": .string("thinking"), "thinking": .string(finished)])],
                messageID: messageID, model: context.model, usage: used, sessionID: sessionID
            ),
            messageID: messageID, model: context.model, usage: used, sessionID: sessionID
        ))]
    }

    private func result(aborted: Bool) -> AgentResult {
        let failed = !aborted && (lastStopReason == "error" || lastStopReason == "length")
        let summary = failed ? (lastError.isEmpty ? "Pi stopped with \(lastStopReason)." : lastError) : ""
        let subtype = aborted || failed ? "error_during_execution" : "success"
        let used = agentUsage(usage)
        let stopReason = aborted ? "cancelled" : lastStopReason.isEmpty ? "end_turn" : lastStopReason
        return AgentResult(
            usage: used, summary: summary, isError: failed, subtype: subtype, numTurns: 1,
            stopReason: stopReason,
            raw: Self.resultLine(
                subtype: subtype, isError: failed, summary: summary, usage: used,
                model: context.model, sessionID: sessionID
            ),
            sessionID: sessionID
        )
    }

    func agentUsage(_ usage: PiUsage) -> AgentUsage {
        AgentUsage(
            inputTokens: usage.input,
            outputTokens: usage.output,
            cacheReadTokens: usage.cacheRead,
            cacheCreationTokens: usage.cacheWrite,
            thinkingTokens: usage.reasoning,
            costUSD: usage.cost,
            contextTokens: context.contextWindow
        )
    }

    static func resultLine(
        subtype: String, isError: Bool, summary: String, usage: AgentUsage, model: String, sessionID: String
    ) -> Data {
        var result: [String: JSONValue] = [
            "type": .string("result"),
            "subtype": .string(subtype),
            "is_error": .bool(isError),
            "result": .string(summary),
            "duration_ms": .integer(0),
            "num_turns": .integer(1),
            "session_id": .string(sessionID),
            "total_cost_usd": .number(usage.costUSD),
            "usage": ACPTranslation.encode(usage),
        ]
        if usage.contextTokens > 0 {
            result["modelUsage"] = .object([model: .object(["contextWindow": .integer(usage.contextTokens)])])
        }
        return ACPTranslation.line(.object(result))
    }
}
