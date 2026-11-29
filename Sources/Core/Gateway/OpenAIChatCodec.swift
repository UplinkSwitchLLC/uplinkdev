import Foundation

public enum OpenAIChatCodec: GatewayClientCodec {
    public static let wire = GatewayWireProtocol.openAIChat

    public static func decodeRequest(_ body: GatewayJSON) throws -> GatewayCanonicalRequest {
        guard let fields = body.members else { throw GatewayTranslationError.invalidJSON }
        guard let model = body["model"]?.string else { throw GatewayTranslationError.missing("model") }
        guard let messages = body["messages"]?.items else { throw GatewayTranslationError.missing("messages") }
        var request = GatewayCanonicalRequest(model: model)
        var unknown: [String] = []
        for field in fields {
            let value = field.value
            switch field.key {
            case "model", "messages", "stream_options":
                break
            case "tools":
                request.tools = decodeTools(value, notes: &request.notes)
            case "tool_choice":
                request.toolChoice = decodeToolChoice(value, notes: &request.notes)
            case "parallel_tool_calls":
                request.parallelToolCalls = value.bool
            case "max_completion_tokens":
                request.maxOutputTokens = value.int ?? request.maxOutputTokens
            case "max_tokens":
                if body["max_completion_tokens"]?.int == nil { request.maxOutputTokens = value.int }
            case "temperature":
                request.temperature = value.double
            case "top_p":
                request.topP = value.double
            case "stop":
                request.stop = value.string.map { [$0] } ?? value.items?.compactMap(\.string) ?? []
            case "stream":
                request.stream = value.bool ?? false
            case "reasoning_effort":
                if let effort = value.string { request.reasoning = merged(request.reasoning, effort: effort) }
            case "reasoning":
                if let effort = value["effort"]?.string { request.reasoning = merged(request.reasoning, effort: effort) }
                if let budget = value["max_tokens"]?.int {
                    var reasoning = request.reasoning ?? GatewayReasoning()
                    reasoning.budgetTokens = budget
                    request.reasoning = reasoning
                }
            case "response_format":
                if !value.isNull { addNote("left out response_format, which the upstream protocol cannot carry", to: &request.notes) }
            case "n":
                if let count = value.int, count > 1 { addNote("left out n: \(count), only one choice is supported", to: &request.notes) }
            default:
                unknown.append(field.key)
            }
        }
        try decodeMessages(messages, into: &request)
        if !unknown.isEmpty { request.notes.append("left out: " + unknown.joined(separator: ", ")) }
        return request
    }

    public static func encodeRequest(_ request: GatewayCanonicalRequest, definition: GatewayModelDefinition?) -> GatewayEncodedRequest {
        var notes: [String] = []
        var messages: [GatewayJSON] = []
        if !request.system.isEmpty { messages.append(encodeSystem(request.system, notes: &notes)) }
        let sendsThinking = definition?.supportsReasoning == true
        for message in request.messages {
            switch message.role {
            case .system:
                messages.append(encodeSystem(message.parts, notes: &notes))
            case .user:
                messages += encodeUser(message.parts, notes: &notes)
            case .assistant:
                messages.append(encodeAssistant(message.parts, sendsThinking: sendsThinking, notes: &notes))
            }
        }
        var effort: String?
        if let reasoning = request.reasoning, let wanted = reasoning.effort ?? reasoning.budgetTokens.map(GatewayReasoning.effort(forBudget:)) {
            if definition?.supportsReasoning ?? true {
                effort = wanted
            } else {
                addNote("left out reasoning effort \(wanted), the model is not marked as supporting reasoning", to: &notes)
            }
        }
        let body = GatewayJSON.fields([
            "model": .string(request.model),
            "messages": .array(messages),
            "tools": request.tools.isEmpty ? nil : .array(request.tools.map(encodeTool)),
            "tool_choice": request.toolChoice.map(encodeToolChoice),
            "parallel_tool_calls": request.parallelToolCalls.map(GatewayJSON.bool),
            "max_completion_tokens": request.maxOutputTokens.map(GatewayJSON.integer),
            "temperature": request.temperature.map(GatewayJSON.decimal),
            "top_p": request.topP.map(GatewayJSON.decimal),
            "stop": request.stop.isEmpty ? nil : .array(request.stop.map(GatewayJSON.string)),
            "reasoning_effort": effort.map(GatewayJSON.string),
            "stream": request.stream ? .bool(true) : nil,
            "stream_options": request.stream ? .fields(["include_usage": .bool(true)]) : nil,
        ])
        return GatewayEncodedRequest(body: body, notes: notes)
    }

    public static func decodeResponse(_ body: GatewayJSON) throws -> GatewayCanonicalResponse {
        guard body.members != nil else { throw GatewayTranslationError.invalidJSON }
        if let error = body["error"], !error.isNull {
            throw GatewayTranslationError.unsupported(error["message"]?.string ?? error.string ?? error.text)
        }
        let choices = body["choices"]?.items ?? []
        let choice = choices.first { ($0["index"]?.int ?? 0) == 0 } ?? choices.first
        var parts: [GatewayPart] = []
        if let message = choice?["message"] {
            if let reasoning = reasoningText(message) {
                parts.append(.thinking(text: reasoning, signature: nil, origin: wire))
            }
            parts += textParts(message["content"])
            if let refusal = message["refusal"]?.string, !refusal.isEmpty { parts.append(.text(refusal)) }
            parts += decodeToolCalls(message["tool_calls"])
        }
        return GatewayCanonicalResponse(
            id: body["id"]?.string ?? GatewayIdentifiers.random("chatcmpl-"),
            model: body["model"]?.string ?? "",
            parts: parts,
            stop: stopReason(choice?["finish_reason"]?.string),
            usage: decodeUsage(body["usage"])
        )
    }

    public static func encodeResponse(_ response: GatewayCanonicalResponse, request: GatewayCanonicalRequest) -> GatewayJSON {
        var text = ""
        var thinking = ""
        var signature: String?
        var calls: [GatewayJSON] = []
        for part in response.parts {
            switch part {
            case .text(let value, _):
                text += value
            case .thinking(let value, let signed, let origin):
                thinking += value
                if signature == nil, signed != nil || origin != wire {
                    signature = GatewaySignature.wrap(signed, origin: origin, for: wire)
                }
            case .toolCall(let id, let name, let arguments, _, _):
                calls.append(encodeToolCall(id: id, name: name, arguments: arguments))
            case .image, .redactedThinking, .toolResult, .opaque:
                break
            }
        }
        let message = GatewayJSON.fields([
            "role": .string("assistant"),
            "content": text.isEmpty && !calls.isEmpty ? .null : .string(text),
            "reasoning_content": thinking.isEmpty ? nil : .string(thinking),
            "reasoning_signature": signature.map(GatewayJSON.string),
            "tool_calls": calls.isEmpty ? nil : .array(calls),
        ])
        return .fields([
            "id": .string(response.id),
            "object": .string("chat.completion"),
            "created": .integer(Int(Date().timeIntervalSince1970)),
            "model": .string(response.model.isEmpty ? request.model : response.model),
            "choices": .array([.fields([
                "index": .integer(0),
                "message": message,
                "finish_reason": .string(finishReason(response.stop)),
            ])]),
            "usage": encodeUsage(response.usage),
        ])
    }

    public static func decodeError(status: Int, body: Data) -> GatewayUpstreamError {
        let raw = String(decoding: body, as: UTF8.self)
        guard let json = GatewayJSON.parse(body) else {
            return GatewayUpstreamError(status: status, kind: "", message: String(raw.prefix(2_000)))
        }
        let error = json["error"]
        let detail = json["detail"].map { $0.string ?? $0.text }
        let message = error?["message"]?.string ?? error?.string ?? detail ?? json["message"]?.string ?? String(raw.prefix(2_000))
        let kind = error?["type"]?.string ?? error?["code"]?.string ?? ""
        return GatewayUpstreamError(status: status, kind: kind, message: message)
    }

    public static func encodeError(_ error: GatewayUpstreamError) -> GatewayJSON {
        .fields([
            "error": .fields([
                "message": .string(error.message),
                "type": .string(errorType(error)),
                "param": .null,
                "code": .integer(error.status),
            ]),
        ])
    }

    public static func makeStreamDecoder() -> any GatewayStreamDecoder {
        OpenAIChatStreamDecoder()
    }

    public static func makeStreamEncoder(request: GatewayCanonicalRequest) -> any GatewayStreamEncoder {
        OpenAIChatStreamEncoder(request: request)
    }

    public static func makeStreamEncoder(request: GatewayCanonicalRequest, origin: GatewayWireProtocol) -> any GatewayStreamEncoder {
        OpenAIChatStreamEncoder(request: request, origin: origin)
    }
}

extension OpenAIChatCodec {
    static func addNote(_ note: String, to notes: inout [String]) {
        if !notes.contains(note) { notes.append(note) }
    }

    private static func merged(_ reasoning: GatewayReasoning?, effort: String) -> GatewayReasoning {
        var reasoning = reasoning ?? GatewayReasoning()
        reasoning.effort = effort
        return reasoning
    }

    private static func decodeMessages(_ messages: [GatewayJSON], into request: inout GatewayCanonicalRequest) throws {
        var seenConversation = false
        var previousWasTool = false
        for message in messages {
            guard let role = message["role"]?.string else { throw GatewayTranslationError.missing("role on a message") }
            let isTool = role == "tool"
            defer { previousWasTool = isTool }
            switch role {
            case "system", "developer":
                let parts = contentParts(message["content"], notes: &request.notes)
                if seenConversation {
                    request.messages.append(GatewayMessage(role: .system, parts: parts))
                } else {
                    request.system += parts
                }
            case "user":
                seenConversation = true
                request.messages.append(GatewayMessage(role: .user, parts: contentParts(message["content"], notes: &request.notes)))
            case "assistant":
                seenConversation = true
                request.messages.append(GatewayMessage(role: .assistant, parts: assistantParts(message, notes: &request.notes)))
            case "tool":
                seenConversation = true
                let result = GatewayPart.toolResult(
                    id: message["tool_call_id"]?.string ?? "",
                    content: contentParts(message["content"], notes: &request.notes)
                )
                if previousWasTool, let last = request.messages.indices.last {
                    request.messages[last].parts.append(result)
                } else {
                    request.messages.append(GatewayMessage(role: .user, parts: [result]))
                }
            default:
                addNote("left out a message with role \(role)", to: &request.notes)
            }
        }
    }

    private static func contentParts(_ content: GatewayJSON?, notes: inout [String]) -> [GatewayPart] {
        if let text = content?.string { return text.isEmpty ? [] : [.text(text)] }
        var parts: [GatewayPart] = []
        for item in content?.items ?? [] {
            let cache = item["cache_control"]
            switch item["type"]?.string ?? "text" {
            case "text", "input_text", "refusal":
                if let text = item["text"]?.string ?? item["refusal"]?.string { parts.append(.text(text, cache: cache)) }
            case "image_url":
                if let url = item["image_url"]?["url"]?.string ?? item["image_url"]?.string {
                    parts.append(.image(imageSource(url), cache: cache))
                }
            case let other:
                addNote("left out a content part of type \(other)", to: &notes)
            }
        }
        return parts
    }

    private static func textParts(_ content: GatewayJSON?) -> [GatewayPart] {
        if let text = content?.string { return text.isEmpty ? [] : [.text(text)] }
        return (content?.items ?? []).compactMap { item in
            (item["text"]?.string).map { GatewayPart.text($0, cache: item["cache_control"]) }
        }
    }

    private static func imageSource(_ url: String) -> GatewayImageSource {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return .url(url) }
        let header = url[url.index(url.startIndex, offsetBy: 5) ..< comma]
        guard header.hasSuffix(";base64") else { return .url(url) }
        return .base64(mediaType: String(header.dropLast(7)), data: String(url[url.index(after: comma)...]))
    }

    private static func assistantParts(_ message: GatewayJSON, notes: inout [String]) -> [GatewayPart] {
        var parts: [GatewayPart] = []
        let unwrapped = GatewaySignature.unwrap(message["reasoning_signature"]?.string, receivedOn: wire)
        let reasoning = reasoningText(message)
        if reasoning != nil || unwrapped.signature != nil {
            parts.append(.thinking(text: reasoning ?? "", signature: unwrapped.signature, origin: unwrapped.origin))
        }
        parts += contentParts(message["content"], notes: &notes)
        if let refusal = message["refusal"]?.string, !refusal.isEmpty { parts.append(.text(refusal)) }
        parts += decodeToolCalls(message["tool_calls"])
        return parts
    }

    static func reasoningText(_ object: GatewayJSON?) -> String? {
        for key in ["reasoning_content", "reasoning"] {
            if let text = object?[key]?.string, !text.isEmpty { return text }
        }
        return nil
    }

    private static func decodeToolCalls(_ calls: GatewayJSON?) -> [GatewayPart] {
        (calls?.items ?? []).map { call in
            let function = call["function"]
            let arguments = function?["arguments"]
            return .toolCall(
                id: call["id"]?.string ?? GatewayIdentifiers.random("call_"),
                name: function?["name"]?.string ?? "",
                arguments: arguments?.string ?? (arguments.map { $0.isNull ? "" : $0.text } ?? "")
            )
        }
    }

    private static func decodeTools(_ tools: GatewayJSON, notes: inout [String]) -> [GatewayTool] {
        var out: [GatewayTool] = []
        for tool in tools.items ?? [] {
            let type = tool["type"]?.string ?? "function"
            guard type == "function", let function = tool["function"], let name = function["name"]?.string else {
                addNote("left out a tool of type \(type)", to: &notes)
                continue
            }
            out.append(GatewayTool(
                name: name,
                description: function["description"]?.string,
                schema: function["parameters"] ?? .fields(["type": .string("object"), "properties": .object([])]),
                strict: function["strict"]?.bool,
                cache: tool["cache_control"]
            ))
        }
        return out
    }

    private static func decodeToolChoice(_ choice: GatewayJSON, notes: inout [String]) -> GatewayToolChoice? {
        switch choice.string {
        case "auto": return .automatic
        case "none": return GatewayToolChoice.none
        case "required": return .required
        default: break
        }
        if let name = choice["function"]?["name"]?.string { return .tool(name) }
        if !choice.isNull { addNote("left out tool_choice \(choice.text)", to: &notes) }
        return nil
    }

    private static func encodeSystem(_ parts: [GatewayPart], notes: inout [String]) -> GatewayJSON {
        var texts: [(String, GatewayJSON?)] = []
        for part in parts {
            if case .text(let text, let cache) = part {
                texts.append((text, cache))
            } else {
                addNote("left out a non-text part of a system message", to: &notes)
            }
        }
        let content: GatewayJSON = texts.contains { $0.1 != nil }
            ? .array(texts.map { textPart($0.0, cache: $0.1) })
            : .string(texts.map(\.0).joined(separator: "\n\n"))
        return .fields(["role": .string("system"), "content": content])
    }

    private static func encodeUser(_ parts: [GatewayPart], notes: inout [String]) -> [GatewayJSON] {
        var messages: [GatewayJSON] = []
        var rest: [GatewayJSON] = []
        var plain: String?
        for part in parts {
            switch part {
            case .toolResult(let id, let content, let isError, _, let cache):
                messages.append(.fields([
                    "role": .string("tool"), "tool_call_id": .string(id), "content": toolResultContent(content, cache: cache, notes: &notes),
                ]))
                let images = content.compactMap(imagePart)
                if !images.isEmpty {
                    rest += images
                    addNote("sent the images of a tool result in a user message after the tool messages", to: &notes)
                }
                if isError { addNote("left out the error flag of a tool result", to: &notes) }
            case .text(let text, let cache):
                plain = cache == nil && rest.isEmpty && plain == nil ? text : nil
                rest.append(textPart(text, cache: cache))
            case .image:
                plain = nil
                if let image = imagePart(part) { rest.append(image) }
            case .thinking, .redactedThinking, .toolCall, .opaque:
                addNote("left out a part of a user message that Chat Completions cannot carry", to: &notes)
            }
        }
        if !rest.isEmpty {
            let content: GatewayJSON = rest.count == 1 && plain != nil ? .string(plain ?? "") : .array(rest)
            messages.append(.fields(["role": .string("user"), "content": content]))
        } else if messages.isEmpty {
            messages.append(.fields(["role": .string("user"), "content": .string("")]))
        }
        return messages
    }

    private static func encodeAssistant(_ parts: [GatewayPart], sendsThinking: Bool, notes: inout [String]) -> GatewayJSON {
        var text = ""
        var thinking = ""
        var calls: [GatewayJSON] = []
        for part in parts {
            switch part {
            case .text(let value, _):
                text += value
            case .thinking(let value, _, _):
                if sendsThinking {
                    thinking += value
                } else {
                    addNote("left out thinking, the model is not marked as supporting reasoning", to: &notes)
                }
            case .redactedThinking:
                addNote("left out redacted thinking", to: &notes)
            case .toolCall(let id, let name, let arguments, _, _):
                calls.append(encodeToolCall(id: id, name: name, arguments: arguments))
            case .image, .toolResult, .opaque:
                addNote("left out a part of an assistant message that Chat Completions cannot carry", to: &notes)
            }
        }
        return .fields([
            "role": .string("assistant"),
            "content": text.isEmpty && !calls.isEmpty ? .null : .string(text),
            "reasoning_content": thinking.isEmpty ? nil : .string(thinking),
            "tool_calls": calls.isEmpty ? nil : .array(calls),
        ])
    }

    private static func toolResultContent(_ content: [GatewayPart], cache: GatewayJSON?, notes: inout [String]) -> GatewayJSON {
        let texts: [(text: String, cache: GatewayJSON?)] = content.compactMap { part in
            if case .text(let text, let marker) = part { return (text, marker) }
            return nil
        }
        let joined = texts.map(\.text).joined(separator: "\n")
        guard cache != nil || texts.contains(where: { $0.cache != nil }) else { return .string(joined) }
        guard !texts.isEmpty, !joined.isEmpty else {
            addNote("left out a cache breakpoint on an empty tool result", to: &notes)
            return .string(joined)
        }
        return .array(texts.enumerated().map { index, part in
            textPart(part.text, cache: part.cache ?? (index == texts.count - 1 ? cache : nil))
        })
    }

    private static func textPart(_ text: String, cache: GatewayJSON?) -> GatewayJSON {
        .fields(["type": .string("text"), "text": .string(text), "cache_control": cache])
    }

    private static func imagePart(_ part: GatewayPart) -> GatewayJSON? {
        guard case .image(let source, let cache) = part else { return nil }
        let url = switch source {
        case .base64(let mediaType, let data): "data:\(mediaType);base64,\(data)"
        case .url(let url): url
        }
        return .fields(["type": .string("image_url"), "image_url": .fields(["url": .string(url)]), "cache_control": cache])
    }

    private static func encodeToolCall(id: String, name: String, arguments: String) -> GatewayJSON {
        .fields([
            "id": .string(id),
            "type": .string("function"),
            "function": .fields(["name": .string(name), "arguments": .string(arguments.isEmpty ? "{}" : arguments)]),
        ])
    }

    private static func encodeTool(_ tool: GatewayTool) -> GatewayJSON {
        .fields([
            "type": .string("function"),
            "function": .fields([
                "name": .string(tool.name),
                "description": tool.description.map(GatewayJSON.string),
                "parameters": tool.kind == .custom ? GatewayTool.customInputSchema : tool.schema,
                "strict": tool.strict.map(GatewayJSON.bool),
            ]),
            "cache_control": tool.cache,
        ])
    }

    private static func encodeToolChoice(_ choice: GatewayToolChoice) -> GatewayJSON {
        switch choice {
        case .automatic: .string("auto")
        case .none: .string("none")
        case .required: .string("required")
        case .tool(let name): .fields(["type": .string("function"), "function": .fields(["name": .string(name)])])
        }
    }

    static func stopReason(_ reason: String?) -> GatewayStopReason {
        switch reason {
        case nil, "stop": .endTurn
        case "length": .maxTokens
        case "tool_calls", "function_call": .toolUse
        case "content_filter": .refusal
        case let other?: .other(other)
        }
    }

    static func finishReason(_ stop: GatewayStopReason) -> String {
        switch stop {
        case .endTurn, .stopSequence: "stop"
        case .maxTokens: "length"
        case .toolUse: "tool_calls"
        case .refusal: "content_filter"
        case .other(let raw): raw
        }
    }

    static func decodeUsage(_ usage: GatewayJSON?) -> GatewayUsage {
        guard let usage, usage.members != nil else { return GatewayUsage() }
        let prompt = usage["prompt_tokens"]?.int ?? 0
        let cached = usage["prompt_tokens_details"]?["cached_tokens"]?.int
            ?? usage["prompt_cache_hit_tokens"]?.int
            ?? usage["cache_read_input_tokens"]?.int
            ?? 0
        let written = usage["cache_creation_input_tokens"]?.int ?? 0
        return GatewayUsage(
            freshInput: max(0, prompt - cached - written),
            cacheRead: cached,
            cacheWrite: written,
            output: usage["completion_tokens"]?.int ?? 0,
            reasoning: usage["completion_tokens_details"]?["reasoning_tokens"]?.int ?? 0
        )
    }

    static func encodeUsage(_ usage: GatewayUsage) -> GatewayJSON {
        .fields([
            "prompt_tokens": .integer(usage.inputTokens),
            "completion_tokens": .integer(usage.output),
            "total_tokens": .integer(usage.inputTokens + usage.output),
            "prompt_tokens_details": .fields(["cached_tokens": .integer(usage.cacheRead)]),
            "completion_tokens_details": .fields(["reasoning_tokens": .integer(usage.reasoning)]),
        ])
    }

    private static func errorType(_ error: GatewayUpstreamError) -> String {
        guard error.kind.isEmpty else { return error.kind }
        return switch error.status {
        case 400: "invalid_request_error"
        case 401: "authentication_error"
        case 402: "insufficient_quota"
        case 403: "permission_error"
        case 404: "not_found_error"
        case 429: "rate_limit_error"
        default: "server_error"
        }
    }

    static func errorObject(status: Int, kind: String, message: String) -> GatewayJSON {
        encodeError(GatewayUpstreamError(status: status, kind: kind, message: message))
    }
}
