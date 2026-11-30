import Foundation

public enum AnthropicMessagesCodec: GatewayClientCodec {
    public static let wire = GatewayWireProtocol.anthropicMessages
    public static let fallbackMaxTokens = 8_192
    public static let minimumThinkingBudget = 1_024
    public static let answerAllowance = 4_096

    private static let requestFields: Set<String> = [
        "model", "max_tokens", "system", "messages", "tools", "tool_choice", "temperature", "top_p",
        "stop_sequences", "stream", "thinking", "output_config", "metadata",
    ]

    private static let passedStopReasons: Set<String> = ["pause_turn", "model_context_window_exceeded"]

    public static func decodeRequest(_ body: GatewayJSON) throws -> GatewayCanonicalRequest {
        guard let members = body.members else { throw GatewayTranslationError.invalidJSON }
        guard let model = body["model"]?.string else { throw GatewayTranslationError.missing("model") }
        guard let messages = body["messages"]?.items else { throw GatewayTranslationError.missing("messages") }
        var request = GatewayCanonicalRequest(model: model)
        request.system = try decodeSystem(body["system"], notes: &request.notes)
        var conversation = try messages.map(decodeMessage)[...]
        while let first = conversation.first, first.role == .system {
            request.system += first.parts
            conversation = conversation.dropFirst()
        }
        request.messages = Array(conversation)
        request.tools = decodeTools(body["tools"], notes: &request.notes)
        decodeToolChoice(body["tool_choice"], into: &request)
        request.maxOutputTokens = body["max_tokens"]?.int
        request.temperature = body["temperature"]?.double
        request.topP = body["top_p"]?.double
        request.stop = body["stop_sequences"]?.items?.compactMap(\.string) ?? []
        request.stream = body["stream"]?.bool ?? false
        request.reasoning = decodeReasoning(body["thinking"], effort: body["output_config"]?["effort"]?.string)
        for field in members where !requestFields.contains(field.key) {
            request.notes.append("Left out the request field \(field.key).")
        }
        for field in body["output_config"]?.members ?? [] where field.key != "effort" {
            request.notes.append("Left out the request field output_config.\(field.key).")
        }
        return request
    }

    private static func decodeSystem(_ value: GatewayJSON?, notes: inout [String]) throws -> [GatewayPart] {
        switch value {
        case nil, .null?:
            return []
        case .string(let text)?:
            return [.text(text)]
        case .array(let blocks)?:
            return blocks.compactMap { block in
                if block["type"]?.string == "text", let text = block["text"]?.string {
                    return .text(text, cache: block["cache_control"])
                }
                notes.append("Left out a system block of type \(block["type"]?.string ?? "unknown").")
                return nil
            }
        default:
            throw GatewayTranslationError.unsupported("The system prompt must be a string or an array of text blocks.")
        }
    }

    private static func decodeMessage(_ item: GatewayJSON) throws -> GatewayMessage {
        let role: GatewayRole
        switch item["role"]?.string {
        case "user": role = .user
        case "assistant": role = .assistant
        case "system", "developer": role = .system
        case let other: throw GatewayTranslationError.unsupported("Anthropic Messages has no message role \(other ?? "(missing)").")
        }
        switch item["content"] {
        case .string(let text)?:
            return GatewayMessage(role: role, parts: [.text(text)])
        case .array(let blocks)?:
            return GatewayMessage(role: role, parts: blocks.map(decodeBlock))
        default:
            throw GatewayTranslationError.missing("message content")
        }
    }

    static func decodeBlock(_ block: GatewayJSON) -> GatewayPart {
        let cache = block["cache_control"]
        switch block["type"]?.string {
        case "text":
            if let text = block["text"]?.string { return .text(text, cache: cache) }
        case "image":
            if let source = block["source"].flatMap(decodeImageSource) { return .image(source, cache: cache) }
        case "tool_use":
            if let id = block["id"]?.string, let name = block["name"]?.string {
                return .toolCall(id: id, name: name, arguments: block["input"]?.text ?? "{}", cache: cache)
            }
        case "tool_result":
            if let id = block["tool_use_id"]?.string {
                return .toolResult(
                    id: id,
                    content: decodeResultContent(block["content"]),
                    isError: block["is_error"]?.bool ?? false,
                    cache: cache
                )
            }
        case "thinking":
            if let text = block["thinking"]?.string {
                let unwrapped = GatewaySignature.unwrap(block["signature"]?.string, receivedOn: wire)
                return .thinking(text: text, signature: unwrapped.signature, origin: unwrapped.origin)
            }
        case "redacted_thinking":
            if let data = block["data"]?.string {
                let unwrapped = GatewaySignature.unwrap(data, receivedOn: wire)
                return .redactedThinking(data: unwrapped.signature ?? "", origin: unwrapped.origin)
            }
        default:
            break
        }
        return .opaque(origin: wire, block)
    }

    private static func decodeResultContent(_ value: GatewayJSON?) -> [GatewayPart] {
        switch value {
        case .string(let text)?: [.text(text)]
        case .array(let blocks)?: blocks.map(decodeBlock)
        default: []
        }
    }

    private static func decodeImageSource(_ source: GatewayJSON) -> GatewayImageSource? {
        switch source["type"]?.string {
        case "base64":
            guard let mediaType = source["media_type"]?.string, let data = source["data"]?.string else { return nil }
            return .base64(mediaType: mediaType, data: data)
        case "url":
            return source["url"]?.string.map(GatewayImageSource.url)
        default:
            return nil
        }
    }

    private static func decodeTools(_ value: GatewayJSON?, notes: inout [String]) -> [GatewayTool] {
        (value?.items ?? []).compactMap { tool in
            guard let name = tool["name"]?.string else {
                notes.append("Left out a tool that has no name.")
                return nil
            }
            if let type = tool["type"]?.string, type != "custom" {
                notes.append("Left out the provider-hosted tool \(name) (\(type)).")
                return nil
            }
            return GatewayTool(
                name: name,
                description: tool["description"]?.string,
                schema: tool["input_schema"] ?? .fields(["type": .string("object")]),
                cache: tool["cache_control"]
            )
        }
    }

    private static func decodeToolChoice(_ value: GatewayJSON?, into request: inout GatewayCanonicalRequest) {
        guard let choice = value, choice.members != nil else { return }
        switch choice["type"]?.string {
        case "auto": request.toolChoice = .automatic
        case "any": request.toolChoice = .required
        case "none": request.toolChoice = GatewayToolChoice.none
        case "tool": request.toolChoice = choice["name"]?.string.map(GatewayToolChoice.tool)
        default: break
        }
        if choice["disable_parallel_tool_use"]?.bool == true { request.parallelToolCalls = false }
    }

    private static func decodeReasoning(_ thinking: GatewayJSON?, effort: String?) -> GatewayReasoning? {
        switch thinking?["type"]?.string {
        case "enabled": GatewayReasoning(effort: effort, budgetTokens: thinking?["budget_tokens"]?.int)
        case "adaptive": GatewayReasoning(effort: effort ?? "medium")
        default: effort.map { GatewayReasoning(effort: $0) }
        }
    }

    public static func encodeRequest(_ request: GatewayCanonicalRequest, definition: GatewayModelDefinition?) -> GatewayEncodedRequest {
        var notes: [String] = []
        var system = request.system
        var conversation = request.messages[...]
        while let first = conversation.first, first.role == .system {
            system += first.parts
            conversation = conversation.dropFirst()
        }
        let systemValue = encodeSystem(system, notes: &notes)
        let messages = encodeMessages(Array(conversation), notes: &notes)
        let tools = request.tools.map { encodeTool($0, notes: &notes) }
        var toolChoice = encodeToolChoice(request.toolChoice, parallel: request.parallelToolCalls)
        if tools.isEmpty, toolChoice != nil {
            if request.toolChoice != nil { notes.append("Left out tool_choice because the request has no tools.") }
            toolChoice = nil
        }
        var maxTokens: Int
        if let given = request.maxOutputTokens ?? definition?.maxOutputTokens {
            maxTokens = given
        } else {
            maxTokens = fallbackMaxTokens
            notes.append("Sent max_tokens \(fallbackMaxTokens) because the request and the model set no output limit.")
        }
        let mode = AnthropicThinking.tableMode(request.model) ?? .budget
        let effort = mode == .adaptive ? request.reasoning.flatMap(AnthropicThinking.level(for:)) : nil
        let budget = mode == .budget
            ? thinkingBudget(request.reasoning, maxTokens: &maxTokens, cap: definition?.maxOutputTokens, notes: &notes)
            : nil
        let thinking: GatewayJSON? = if let budget {
            .fields(["type": .string("enabled"), "budget_tokens": .integer(budget)])
        } else if effort != nil {
            .fields(["type": .string("adaptive")])
        } else {
            nil
        }
        var temperature = request.temperature
        var topP = request.topP
        if thinking != nil {
            if let value = temperature, value != 1 {
                temperature = nil
                notes.append("Left out temperature \(value) because Anthropic does not accept it with thinking enabled.")
            }
            if let value = topP {
                topP = nil
                notes.append("Left out top_p \(value) because Anthropic does not accept it with thinking enabled.")
            }
        }
        let body = GatewayJSON.fields([
            "model": .string(request.model),
            "max_tokens": .integer(maxTokens),
            "system": systemValue,
            "messages": .array(messages),
            "tools": tools.isEmpty ? nil : .array(tools),
            "tool_choice": toolChoice,
            "thinking": thinking,
            "output_config": effort.map { .fields(["effort": .string($0)]) },
            "temperature": temperature.map(GatewayJSON.decimal),
            "top_p": topP.map(GatewayJSON.decimal),
            "stop_sequences": request.stop.isEmpty ? nil : .array(request.stop.map(GatewayJSON.string)),
            "stream": request.stream ? .bool(true) : nil,
        ])
        var seen: Set<String> = []
        return GatewayEncodedRequest(body: body, notes: notes.filter { seen.insert($0).inserted })
    }

    private static func thinkingBudget(
        _ reasoning: GatewayReasoning?,
        maxTokens: inout Int,
        cap: Int?,
        notes: inout [String]
    ) -> Int? {
        guard let reasoning else { return nil }
        var budget: Int
        if let tokens = reasoning.budgetTokens, tokens > 0 {
            budget = tokens
        } else if let effort = reasoning.effort, GatewayReasoning.budget(forEffort: effort) > 0 {
            budget = GatewayReasoning.budget(forEffort: effort)
        } else {
            return nil
        }
        if budget < minimumThinkingBudget {
            budget = minimumThinkingBudget
            notes.append("Raised the thinking budget to the Anthropic minimum of \(minimumThinkingBudget) tokens.")
        }
        guard maxTokens <= budget else { return budget }
        var raised = budget + answerAllowance
        if let cap, raised > cap {
            let fitted = max(minimumThinkingBudget, cap - answerAllowance)
            guard fitted < cap else {
                notes.append("Left out thinking because the model's output limit of \(cap) tokens leaves no room for a thinking budget.")
                return nil
            }
            raised = cap
            budget = min(budget, fitted)
            notes.append("Lowered the thinking budget to \(budget) tokens to fit the model's output limit of \(cap) tokens.")
        }
        maxTokens = raised
        notes.append("Raised max_tokens to \(raised) so it exceeds the thinking budget of \(budget) tokens.")
        return budget
    }

    private static func encodeSystem(_ parts: [GatewayPart], notes: inout [String]) -> GatewayJSON? {
        var texts: [(text: String, cache: GatewayJSON?)] = []
        for part in parts {
            if case .text(let text, let cache) = part {
                texts.append((text, cache))
            } else {
                notes.append("Left out a system prompt part that is not text.")
            }
        }
        guard !texts.isEmpty else { return nil }
        if texts.count == 1, texts[0].cache == nil { return .string(texts[0].text) }
        return .array(texts.map { textBlock($0.text, cache: $0.cache) })
    }

    private static func encodeMessages(_ messages: [GatewayMessage], notes: inout [String]) -> [GatewayJSON] {
        var turns: [(role: String, blocks: [GatewayJSON])] = []
        for message in messages {
            let role: String
            let blocks: [GatewayJSON]
            if message.role == .system {
                notes.append("Sent a system message from later in the conversation as a user message.")
                role = GatewayRole.user.rawValue
                blocks = message.parts.compactMap { part in
                    guard case .text(let text, let cache) = part else {
                        notes.append("Left out a system message part that is not text.")
                        return nil
                    }
                    return textBlock(text, cache: cache)
                }
            } else {
                role = message.role.rawValue
                blocks = message.parts.compactMap { encodePart($0, notes: &notes) }
            }
            guard !blocks.isEmpty else { continue }
            if turns.last?.role == role {
                turns[turns.count - 1].blocks += blocks
            } else {
                turns.append((role, blocks))
            }
        }
        return turns.map { turn in
            let content: GatewayJSON = if turn.blocks.count == 1, let text = plainText(turn.blocks[0]) {
                .string(text)
            } else {
                .array(turn.blocks)
            }
            return .fields(["role": .string(turn.role), "content": content])
        }
    }

    private static func plainText(_ block: GatewayJSON) -> String? {
        guard block.members?.count == 2, block["type"]?.string == "text" else { return nil }
        return block["text"]?.string
    }

    private static func encodePart(_ part: GatewayPart, notes: inout [String]) -> GatewayJSON? {
        switch part {
        case .text(let text, let cache):
            return textBlock(text, cache: cache)
        case .image(let source, let cache):
            return imageBlock(source, cache: cache)
        case .thinking(let text, let signature, let origin):
            guard origin == wire else {
                notes.append("Left out thinking from \(origin.label) because Anthropic cannot verify its signature.")
                return nil
            }
            guard let signature, !signature.isEmpty else {
                notes.append("Left out a thinking block that has no signature.")
                return nil
            }
            return .fields(["type": .string("thinking"), "thinking": .string(text), "signature": .string(signature)])
        case .redactedThinking(let data, let origin):
            guard origin == wire else {
                notes.append("Left out redacted thinking from \(origin.label) because Anthropic cannot decrypt it.")
                return nil
            }
            return .fields(["type": .string("redacted_thinking"), "data": .string(data)])
        case .toolCall(let id, let name, let arguments, _, let cache):
            return .fields([
                "type": .string("tool_use"),
                "id": .string(id),
                "name": .string(name),
                "input": toolInput(arguments, name: name, notes: &notes),
                "cache_control": cache,
            ])
        case .toolResult(let id, let content, let isError, _, let cache):
            return .fields([
                "type": .string("tool_result"),
                "tool_use_id": .string(id),
                "content": resultContent(content, notes: &notes),
                "is_error": isError ? .bool(true) : nil,
                "cache_control": cache,
            ])
        case .opaque(let origin, let json):
            guard origin == wire else {
                notes.append("Left out a \(origin.label) item that Anthropic Messages cannot carry.")
                return nil
            }
            return json
        }
    }

    private static func resultContent(_ content: [GatewayPart], notes: inout [String]) -> GatewayJSON? {
        if content.isEmpty { return nil }
        if content.count == 1, case .text(let text, nil) = content[0] { return .string(text) }
        return .array(content.compactMap { encodePart($0, notes: &notes) })
    }

    private static func toolInput(_ arguments: String, name: String, notes: inout [String]) -> GatewayJSON {
        if arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .object([]) }
        if let parsed = GatewayJSON.parse(arguments), parsed.members != nil { return parsed }
        notes.append("Sent {} as the input of the \(name) tool call because its arguments are not a JSON object.")
        return .object([])
    }

    static func textBlock(_ text: String, cache: GatewayJSON?) -> GatewayJSON {
        .fields(["type": .string("text"), "text": .string(text), "cache_control": cache])
    }

    static func imageBlock(_ source: GatewayImageSource, cache: GatewayJSON?) -> GatewayJSON {
        let wireSource: GatewayJSON = switch source {
        case .base64(let mediaType, let data):
            .fields(["type": .string("base64"), "media_type": .string(mediaType), "data": .string(data)])
        case .url(let url):
            .fields(["type": .string("url"), "url": .string(url)])
        }
        return .fields(["type": .string("image"), "source": wireSource, "cache_control": cache])
    }

    private static func encodeTool(_ tool: GatewayTool, notes: inout [String]) -> GatewayJSON {
        if tool.strict == true { notes.append("Left out strict on the \(tool.name) tool.") }
        return .fields([
            "name": .string(tool.name),
            "description": tool.description.map(GatewayJSON.string),
            "input_schema": tool.schema,
            "cache_control": tool.cache,
        ])
    }

    private static func encodeToolChoice(_ choice: GatewayToolChoice?, parallel: Bool?) -> GatewayJSON? {
        var value: GatewayJSON? = switch choice {
        case .automatic?: .fields(["type": .string("auto")])
        case .required?: .fields(["type": .string("any")])
        case .some(GatewayToolChoice.none): .fields(["type": .string("none")])
        case .tool(let name)?: .fields(["type": .string("tool"), "name": .string(name)])
        case nil: nil
        }
        if parallel == false, choice != GatewayToolChoice.none {
            value = (value ?? .fields(["type": .string("auto")])).setting("disable_parallel_tool_use", to: .bool(true))
        }
        return value
    }

    public static func decodeResponse(_ body: GatewayJSON) throws -> GatewayCanonicalResponse {
        guard body.members != nil else { throw GatewayTranslationError.invalidJSON }
        if body["type"]?.string == "error" {
            throw GatewayTranslationError.unsupported(body["error"]?["message"]?.string ?? "The upstream answered with an error.")
        }
        guard let content = body["content"]?.items else { throw GatewayTranslationError.missing("content") }
        return GatewayCanonicalResponse(
            id: body["id"]?.string ?? GatewayIdentifiers.random("msg_"),
            model: body["model"]?.string ?? "",
            parts: content.map(decodeBlock),
            stop: stopReason(body["stop_reason"]?.string, sequence: body["stop_sequence"]?.string),
            usage: usage(body["usage"])
        )
    }

    public static func encodeResponse(_ response: GatewayCanonicalResponse, request: GatewayCanonicalRequest) -> GatewayJSON {
        let stop = wireStopReason(response.stop)
        return .fields([
            "id": .string(response.id.isEmpty ? GatewayIdentifiers.random("msg_") : response.id),
            "type": .string("message"),
            "role": .string("assistant"),
            "model": .string(response.model.isEmpty ? request.model : response.model),
            "content": .array(response.parts.compactMap(clientBlock)),
            "stop_reason": .string(stop.reason),
            "stop_sequence": stop.sequence.map(GatewayJSON.string) ?? .null,
            "usage": usageJSON(response.usage),
        ])
    }

    private static func clientBlock(_ part: GatewayPart) -> GatewayJSON? {
        switch part {
        case .text(let text, _):
            textBlock(text, cache: nil)
        case .image(let source, _):
            imageBlock(source, cache: nil)
        case .thinking(let text, let signature, let origin):
            .fields([
                "type": .string("thinking"),
                "thinking": .string(text),
                "signature": .string(GatewaySignature.wrap(signature, origin: origin, for: wire)),
            ])
        case .redactedThinking(let data, let origin):
            .fields([
                "type": .string("redacted_thinking"),
                "data": .string(GatewaySignature.wrap(data, origin: origin, for: wire)),
            ])
        case .toolCall(let id, let name, let arguments, _, _):
            .fields([
                "type": .string("tool_use"),
                "id": .string(id),
                "name": .string(name),
                "input": GatewayJSON.parse(arguments).flatMap { $0.members == nil ? nil : $0 } ?? .object([]),
            ])
        case .opaque(let origin, let json):
            origin == wire ? json : nil
        case .toolResult:
            nil
        }
    }

    public static func makeStreamDecoder() -> any GatewayStreamDecoder {
        AnthropicMessagesStreamDecoder()
    }

    public static func makeStreamEncoder(request: GatewayCanonicalRequest) -> any GatewayStreamEncoder {
        AnthropicMessagesStreamEncoder(request: request)
    }

    public static func makeStreamEncoder(request: GatewayCanonicalRequest, origin: GatewayWireProtocol) -> any GatewayStreamEncoder {
        AnthropicMessagesStreamEncoder(request: request, origin: origin)
    }

    public static func decodeError(status: Int, body: Data) -> GatewayUpstreamError {
        if let json = GatewayJSON.parse(body), let message = json["error"]?["message"]?.string {
            return GatewayUpstreamError(status: status, kind: json["error"]?["type"]?.string ?? "", message: message)
        }
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return GatewayUpstreamError(
            status: status,
            kind: "",
            message: text.isEmpty ? "The upstream answered with status \(status)." : String(text.prefix(2_000))
        )
    }

    public static func encodeError(_ error: GatewayUpstreamError) -> GatewayJSON {
        .fields([
            "type": .string("error"),
            "error": .fields([
                "type": .string(error.kind.isEmpty ? errorKind(forStatus: error.status) : error.kind),
                "message": .string(error.message),
            ]),
        ])
    }

    static func errorKind(forStatus status: Int) -> String {
        switch status {
        case 400: "invalid_request_error"
        case 401: "authentication_error"
        case 402: "billing_error"
        case 403: "permission_error"
        case 404: "not_found_error"
        case 413: "request_too_large"
        case 429: "rate_limit_error"
        case 529: "overloaded_error"
        default: "api_error"
        }
    }

    static func status(forErrorKind kind: String) -> Int {
        switch kind {
        case "invalid_request_error": 400
        case "authentication_error": 401
        case "billing_error": 402
        case "permission_error": 403
        case "not_found_error": 404
        case "request_too_large": 413
        case "overloaded_error": 529
        case "rate_limit_error": 429
        default: 500
        }
    }

    static func stopReason(_ raw: String?, sequence: String?) -> GatewayStopReason {
        switch raw {
        case nil, "end_turn": .endTurn
        case "max_tokens": .maxTokens
        case "tool_use": .toolUse
        case "stop_sequence": .stopSequence(sequence)
        case "refusal": .refusal
        case let other?: .other(other)
        }
    }

    static func wireStopReason(_ stop: GatewayStopReason) -> (reason: String, sequence: String?) {
        switch stop {
        case .endTurn: ("end_turn", nil)
        case .maxTokens: ("max_tokens", nil)
        case .toolUse: ("tool_use", nil)
        case .stopSequence(let sequence): ("stop_sequence", sequence)
        case .refusal: ("refusal", nil)
        case .other(let raw): (passedStopReasons.contains(raw) ? raw : "end_turn", nil)
        }
    }

    static func usage(_ json: GatewayJSON?) -> GatewayUsage {
        GatewayUsage(
            freshInput: json?["input_tokens"]?.int ?? 0,
            cacheRead: json?["cache_read_input_tokens"]?.int ?? 0,
            cacheWrite: json?["cache_creation_input_tokens"]?.int ?? 0,
            output: json?["output_tokens"]?.int ?? 0
        )
    }

    static func usageJSON(_ usage: GatewayUsage) -> GatewayJSON {
        .fields([
            "input_tokens": .integer(usage.freshInput),
            "cache_creation_input_tokens": .integer(usage.cacheWrite),
            "cache_read_input_tokens": .integer(usage.cacheRead),
            "output_tokens": .integer(usage.output),
        ])
    }
}
