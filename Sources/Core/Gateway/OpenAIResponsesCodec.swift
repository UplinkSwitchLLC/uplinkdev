import Foundation

public enum OpenAIResponsesCodec: GatewayClientCodec {
    public static let wire = GatewayWireProtocol.openAIResponses

    static let previousResponseMessage =
        "previous_response_id cannot be translated to another protocol: send the whole conversation, with store set to false."

    private static let readKeys: Set<String> = [
        "model", "instructions", "input", "tools", "tool_choice", "parallel_tool_calls", "max_output_tokens",
        "temperature", "top_p", "stream", "store", "reasoning", "text", "include", "previous_response_id",
        "prompt_cache_key", "service_tier", "metadata", "user", "truncation",
    ]

    private static let emptySchema = GatewayJSON.fields([
        "type": .string("object"),
        "properties": .object([]),
    ])

    public static func decodeRequest(_ body: GatewayJSON) throws -> GatewayCanonicalRequest {
        guard let members = body.members else { throw GatewayTranslationError.invalidJSON }
        if let previous = body["previous_response_id"], !previous.isNull {
            throw GatewayTranslationError.unsupported(previousResponseMessage)
        }
        guard let model = body["model"]?.string, !model.isEmpty else { throw GatewayTranslationError.missing("model") }
        var reader = OpenAIResponsesInputReader()
        if let instructions = body["instructions"]?.string, !instructions.isEmpty {
            reader.system.append(.text(instructions))
        }
        switch body["input"] {
        case .string(let text)?:
            reader.read(.fields(["role": .string("user"), "content": .string(text)]))
        case .array(let items)?:
            for item in items { reader.read(item) }
        case nil, .null?:
            break
        default:
            throw GatewayTranslationError.unsupported("input must be a string or an array of items.")
        }
        var notes = reader.notes
        let tools = decodeTools(body["tools"], notes: &notes)
        let toolChoice = decodeToolChoice(body["tool_choice"], notes: &notes)
        if let format = body["text"]?["format"]?["type"]?.string, format != "text" {
            notes.append("left out text.format \(format): the canonical form holds no response format")
        }
        let unknown = members.map(\.key).filter { !readKeys.contains($0) }
        if !unknown.isEmpty { notes.append("left out: " + unknown.joined(separator: ", ")) }
        return GatewayCanonicalRequest(
            model: model,
            system: reader.system,
            messages: reader.messages,
            tools: tools,
            toolChoice: toolChoice,
            parallelToolCalls: body["parallel_tool_calls"]?.bool,
            maxOutputTokens: body["max_output_tokens"]?.int,
            temperature: body["temperature"]?.double,
            topP: body["top_p"]?.double,
            reasoning: decodeReasoning(body["reasoning"]),
            stream: body["stream"]?.bool ?? false,
            notes: notes
        )
    }

    private static func decodeTools(_ value: GatewayJSON?, notes: inout [String]) -> [GatewayTool] {
        var tools: [GatewayTool] = []
        var hosted: [String] = []
        var formats: [String] = []
        for tool in value?.items ?? [] {
            let type = tool["type"]?.string ?? "function"
            guard type == "function" || type == "custom", let name = tool["name"]?.string else {
                if !hosted.contains(type) { hosted.append(type) }
                continue
            }
            if type == "custom" {
                if let format = tool["format"], !format.isNull, format["type"]?.string != "text" { formats.append(name) }
                tools.append(GatewayTool(
                    name: name,
                    description: tool["description"]?.string,
                    schema: GatewayTool.customInputSchema,
                    kind: .custom,
                    cache: tool["cache_control"]
                ))
            } else {
                tools.append(GatewayTool(
                    name: name,
                    description: tool["description"]?.string,
                    schema: tool["parameters"] ?? emptySchema,
                    strict: tool["strict"]?.bool,
                    cache: tool["cache_control"]
                ))
            }
        }
        if !hosted.isEmpty { notes.append("left out hosted tools: " + hosted.joined(separator: ", ")) }
        if !formats.isEmpty { notes.append("left out the input format of custom tools: " + formats.joined(separator: ", ")) }
        return tools
    }

    private static func decodeToolChoice(_ value: GatewayJSON?, notes: inout [String]) -> GatewayToolChoice? {
        switch value {
        case .string("auto")?: return .automatic
        case .string("none")?: return GatewayToolChoice.none
        case .string("required")?: return .required
        case nil, .null?: return nil
        default:
            let type = value?["type"]?.string ?? value?.string ?? "unknown"
            if type == "function" || type == "custom", let name = value?["name"]?.string { return .tool(name) }
            notes.append("left out tool_choice \(type)")
            return nil
        }
    }

    private static func decodeReasoning(_ value: GatewayJSON?) -> GatewayReasoning? {
        let effort = value?["effort"]?.string
        let summary = value?["summary"]?.string
        guard effort != nil || summary != nil else { return nil }
        return GatewayReasoning(effort: effort, summary: summary)
    }

    public static func encodeRequest(_ request: GatewayCanonicalRequest, definition: GatewayModelDefinition?) -> GatewayEncodedRequest {
        var notes: [String] = []
        let instructions = request.system.compactMap(\.text)
        if request.system.contains(where: { $0.text == nil }) { notes.append("left out parts of the system prompt that are not text") }
        var writer = OpenAIResponsesInputWriter()
        for message in request.messages { writer.write(message) }
        notes += writer.notes
        if !request.stop.isEmpty { notes.append("left out stop sequences: the Responses API has none") }
        let reasoning = encodeReasoning(request.reasoning, definition: definition, notes: &notes)
        let customNames = request.customToolNames
        let body = GatewayJSON.fields([
            "model": .string(request.model),
            "instructions": instructions.isEmpty ? nil : .string(instructions.joined(separator: "\n\n")),
            "input": .array(writer.items),
            "tools": request.tools.isEmpty ? nil : .array(request.tools.map(encodeTool)),
            "tool_choice": request.toolChoice.map { encodeToolChoice($0, customNames: customNames) },
            "parallel_tool_calls": request.parallelToolCalls.map { .bool($0) },
            "max_output_tokens": request.maxOutputTokens.map { .integer($0) },
            "temperature": request.temperature.map { .decimal($0) },
            "top_p": request.topP.map { .decimal($0) },
            "reasoning": reasoning.body,
            "stream": .bool(request.stream),
            "store": .bool(false),
            "include": reasoning.requested ? .array([.string("reasoning.encrypted_content")]) : nil,
        ])
        return GatewayEncodedRequest(body: body, notes: notes)
    }

    private static func encodeReasoning(
        _ reasoning: GatewayReasoning?,
        definition: GatewayModelDefinition?,
        notes: inout [String]
    ) -> (body: GatewayJSON?, requested: Bool) {
        guard let reasoning else { return (nil, false) }
        let budgetEffort = reasoning.budgetTokens.map { $0 > 0 ? GatewayReasoning.effort(forBudget: $0) : "none" }
        guard var effort = reasoning.effort ?? budgetEffort else { return (nil, false) }
        if effort.lowercased() == "off" { effort = "none" }
        let requested = effort.lowercased() != "none"
        guard definition?.supportsReasoning != false else {
            if requested { notes.append("left out reasoning: the model does not support it") }
            return (nil, false)
        }
        let summary = reasoning.summary ?? (requested ? "auto" : nil)
        return (.fields(["effort": .string(effort), "summary": summary.map { .string($0) }]), requested)
    }

    private static func encodeTool(_ tool: GatewayTool) -> GatewayJSON {
        if tool.kind == .custom {
            return .fields([
                "type": .string("custom"),
                "name": .string(tool.name),
                "description": tool.description.map { .string($0) },
            ])
        }
        return .fields([
            "type": .string("function"),
            "name": .string(tool.name),
            "description": tool.description.map { .string($0) },
            "parameters": tool.schema,
            "strict": tool.strict.map { .bool($0) },
            "cache_control": tool.cache,
        ])
    }

    private static func encodeToolChoice(_ choice: GatewayToolChoice, customNames: Set<String>) -> GatewayJSON {
        switch choice {
        case .automatic: .string("auto")
        case .none: .string("none")
        case .required: .string("required")
        case .tool(let name):
            .fields(["type": .string(customNames.contains(name) ? "custom" : "function"), "name": .string(name)])
        }
    }

    public static func decodeResponse(_ body: GatewayJSON) throws -> GatewayCanonicalResponse {
        guard body.members != nil else { throw GatewayTranslationError.invalidJSON }
        guard let output = body["output"]?.items else { throw GatewayTranslationError.missing("output") }
        var parts: [GatewayPart] = []
        var refused = false
        for item in output {
            switch item["type"]?.string {
            case "message":
                for part in item["content"]?.items ?? [] {
                    if part["type"]?.string == "refusal" {
                        refused = true
                        parts.append(.text(part["refusal"]?.string ?? ""))
                    } else if let text = part["text"]?.string {
                        parts.append(.text(text))
                    }
                }
            case "function_call":
                parts.append(.toolCall(
                    id: item["call_id"]?.string ?? GatewayIdentifiers.random("call_"),
                    name: item["name"]?.string ?? "",
                    arguments: arguments(item["arguments"])
                ))
            case "custom_tool_call":
                parts.append(.toolCall(
                    id: item["call_id"]?.string ?? GatewayIdentifiers.random("call_"),
                    name: item["name"]?.string ?? "",
                    arguments: GatewayTool.customArguments(item["input"]?.string ?? ""),
                    kind: .custom
                ))
            case "reasoning":
                let signature = item["encrypted_content"]?.string
                parts.append(.thinking(text: reasoningText(item), signature: signature, origin: wire))
            default:
                parts.append(.opaque(origin: wire, item))
            }
        }
        return GatewayCanonicalResponse(
            id: body["id"]?.string ?? GatewayIdentifiers.random("resp_"),
            model: body["model"]?.string ?? "",
            parts: parts,
            stop: stopReason(
                status: body["status"]?.string,
                incomplete: body["incomplete_details"]?["reason"]?.string,
                hasCall: parts.contains(where: \.isToolCall),
                refused: refused
            ),
            usage: decodeUsage(body["usage"])
        )
    }

    public static func encodeResponse(_ response: GatewayCanonicalResponse, request: GatewayCanonicalRequest) -> GatewayJSON {
        let customNames = request.customToolNames
        var items: [GatewayJSON] = []
        var texts: [GatewayJSON] = []
        for part in response.parts {
            if case .text(let text, _) = part {
                texts.append(outputTextPart(text))
                continue
            }
            if !texts.isEmpty {
                items.append(messageItem(id: GatewayIdentifiers.random("msg_"), status: "completed", content: texts))
                texts = []
            }
            switch part {
            case .thinking(let text, let signature, let origin):
                items.append(reasoningItem(id: GatewayIdentifiers.random("rs_"), text: text, signature: signature, origin: origin))
            case .toolCall(let id, let name, let arguments, let kind, _):
                let custom = kind == .custom || customNames.contains(name)
                items.append(toolCallItem(
                    id: GatewayIdentifiers.random(custom ? "ctc_" : "fc_"),
                    callID: id,
                    name: name,
                    arguments: arguments,
                    custom: custom,
                    status: "completed"
                ))
            case .opaque(origin: .openAIResponses, let item):
                items.append(item)
            default:
                break
            }
        }
        if !texts.isEmpty { items.append(messageItem(id: GatewayIdentifiers.random("msg_"), status: "completed", content: texts)) }
        let incomplete = response.stop == .maxTokens
        return responseObject(
            id: responseID(response.id),
            model: response.model,
            createdAt: Int(Date().timeIntervalSince1970),
            status: incomplete ? "incomplete" : "completed",
            items: items,
            usage: response.usage,
            incompleteReason: incomplete ? "max_output_tokens" : nil
        )
    }

    public static func decodeError(status: Int, body: Data) -> GatewayUpstreamError {
        if let error = GatewayJSON.parse(body)?["error"] {
            if let message = error["message"]?.string {
                let kind = error["type"]?.string ?? error["code"]?.string ?? errorType(forStatus: status)
                return GatewayUpstreamError(status: status, kind: kind, message: message)
            }
            if let message = error.string {
                return GatewayUpstreamError(status: status, kind: errorType(forStatus: status), message: message)
            }
        }
        let raw = String(decoding: body, as: UTF8.self)
        return GatewayUpstreamError(status: status, kind: errorType(forStatus: status), message: String(raw.prefix(2_000)))
    }

    public static func encodeError(_ error: GatewayUpstreamError) -> GatewayJSON {
        .fields([
            "error": .fields([
                "message": .string(error.message),
                "type": .string(error.kind.isEmpty ? errorType(forStatus: error.status) : error.kind),
                "param": .null,
                "code": error.kind.isEmpty ? .null : .string(error.kind),
            ]),
        ])
    }

    static func errorType(forStatus status: Int) -> String {
        switch status {
        case 400: "invalid_request_error"
        case 401: "authentication_error"
        case 402: "insufficient_quota"
        case 403: "permission_error"
        case 404: "not_found_error"
        case 429: "rate_limit_error"
        default: "server_error"
        }
    }

    static func status(forCode code: String?) -> Int {
        switch code {
        case "rate_limit_exceeded", "rate_limit_error": 429
        case "insufficient_quota": 402
        case "invalid_prompt", "invalid_request_error", "context_length_exceeded": 400
        default: 500
        }
    }

    static func arguments(_ value: GatewayJSON?) -> String {
        switch value {
        case .string(let text)?: text
        case nil, .null?: ""
        case let other?: other.text
        }
    }

    static func reasoningText(_ item: GatewayJSON) -> String {
        let summary = (item["summary"]?.items ?? []).compactMap { $0["text"]?.string }
        let content = (item["content"]?.items ?? []).compactMap { $0["text"]?.string }
        return (summary.isEmpty ? content : summary).joined(separator: "\n\n")
    }

    static func stopReason(status: String?, incomplete: String?, hasCall: Bool, refused: Bool) -> GatewayStopReason {
        if status == "incomplete" {
            return incomplete == "max_output_tokens" ? .maxTokens : .other(incomplete ?? "incomplete")
        }
        if status == "failed" { return .other("failed") }
        if hasCall { return .toolUse }
        return refused ? .refusal : .endTurn
    }

    static func decodeUsage(_ usage: GatewayJSON?) -> GatewayUsage {
        let input = usage?["input_tokens"]?.int ?? 0
        let cached = usage?["input_tokens_details"]?["cached_tokens"]?.int ?? 0
        return GatewayUsage(
            freshInput: max(0, input - cached),
            cacheRead: cached,
            output: usage?["output_tokens"]?.int ?? 0,
            reasoning: usage?["output_tokens_details"]?["reasoning_tokens"]?.int ?? 0
        )
    }

    static func encodeUsage(_ usage: GatewayUsage) -> GatewayJSON {
        .fields([
            "input_tokens": .integer(usage.inputTokens),
            "input_tokens_details": .fields(["cached_tokens": .integer(usage.cacheRead)]),
            "output_tokens": .integer(usage.output),
            "output_tokens_details": .fields(["reasoning_tokens": .integer(usage.reasoning)]),
            "total_tokens": .integer(usage.inputTokens + usage.output),
        ])
    }

    static func responseID(_ id: String) -> String {
        if id.isEmpty { return GatewayIdentifiers.random("resp_") }
        return id.hasPrefix("resp_") ? id : "resp_" + id
    }

    static func responseObject(
        id: String,
        model: String,
        createdAt: Int,
        status: String,
        items: [GatewayJSON],
        usage: GatewayUsage?,
        incompleteReason: String? = nil,
        error: GatewayJSON? = nil
    ) -> GatewayJSON {
        .fields([
            "id": .string(id),
            "object": .string("response"),
            "created_at": .integer(createdAt),
            "status": .string(status),
            "error": error ?? .null,
            "incomplete_details": incompleteReason.map { .fields(["reason": .string($0)]) } ?? .null,
            "model": .string(model),
            "output": .array(items),
            "usage": usage.map(encodeUsage) ?? .null,
        ])
    }

    static func outputTextPart(_ text: String) -> GatewayJSON {
        .fields(["type": .string("output_text"), "text": .string(text), "annotations": .array([])])
    }

    static func messageItem(id: String, status: String, content: [GatewayJSON]) -> GatewayJSON {
        .fields([
            "type": .string("message"),
            "id": .string(id),
            "status": .string(status),
            "role": .string("assistant"),
            "content": .array(content),
        ])
    }

    static func reasoningItem(id: String, text: String, signature: String?, origin: GatewayWireProtocol) -> GatewayJSON {
        let summary: [GatewayJSON] = text.isEmpty ? [] : [.fields(["type": .string("summary_text"), "text": .string(text)])]
        let encrypted = signature != nil || origin != wire ? GatewaySignature.wrap(signature, origin: origin, for: wire) : nil
        return .fields([
            "type": .string("reasoning"),
            "id": .string(id),
            "summary": .array(summary),
            "encrypted_content": encrypted.map { .string($0) },
        ])
    }

    static func toolCallItem(id: String, callID: String, name: String, arguments: String, custom: Bool, status: String) -> GatewayJSON {
        if custom {
            return .fields([
                "type": .string("custom_tool_call"),
                "id": .string(id),
                "status": .string(status),
                "call_id": .string(callID),
                "name": .string(name),
                "input": .string(arguments.isEmpty ? "" : GatewayTool.customInput(from: arguments)),
            ])
        }
        return .fields([
            "type": .string("function_call"),
            "id": .string(id),
            "status": .string(status),
            "call_id": .string(callID),
            "name": .string(name),
            "arguments": .string(arguments),
        ])
    }

    static func imageSource(_ url: String) -> GatewayImageSource {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return .url(url) }
        let header = url[url.index(url.startIndex, offsetBy: 5) ..< comma]
        guard header.hasSuffix(";base64") else { return .url(url) }
        return .base64(mediaType: String(header.dropLast(7)), data: String(url[url.index(after: comma)...]))
    }

    static func imagePart(_ source: GatewayImageSource, cache: GatewayJSON?) -> GatewayJSON {
        let url = switch source {
        case .url(let url): url
        case .base64(let mediaType, let data): "data:\(mediaType);base64,\(data)"
        }
        return .fields(["type": .string("input_image"), "image_url": .string(url), "cache_control": cache])
    }

    static func resultOutput(_ parts: [GatewayPart]) -> GatewayJSON {
        let hasImage = parts.contains { if case .image = $0 { true } else { false } }
        guard hasImage else { return .string(parts.compactMap(\.text).joined(separator: "\n")) }
        return .array(parts.compactMap { part in
            switch part {
            case .text(let text, let cache):
                .fields(["type": .string("input_text"), "text": .string(text), "cache_control": cache])
            case .image(let source, let cache):
                imagePart(source, cache: cache)
            default:
                nil
            }
        })
    }
}

private struct OpenAIResponsesInputReader {
    var system: [GatewayPart] = []
    var messages: [GatewayMessage] = []
    private var leftOut: [String] = []

    var notes: [String] {
        leftOut.isEmpty ? [] : ["left out input items: " + leftOut.joined(separator: ", ")]
    }

    mutating func read(_ item: GatewayJSON) {
        let type = item["type"]?.string ?? "message"
        switch type {
        case "message":
            message(item)
        case "function_call":
            assistant([.toolCall(id: callID(item), name: item["name"]?.string ?? "", arguments: OpenAIResponsesCodec.arguments(item["arguments"]))], opensTurn: false)
        case "custom_tool_call":
            let arguments = GatewayTool.customArguments(item["input"]?.string ?? "")
            assistant([.toolCall(id: callID(item), name: item["name"]?.string ?? "", arguments: arguments, kind: .custom)], opensTurn: false)
        case "function_call_output":
            user([.toolResult(id: callID(item), content: content(item["output"]), kind: .function)], isResult: true)
        case "custom_tool_call_output":
            user([.toolResult(id: callID(item), content: content(item["output"]), kind: .custom)], isResult: true)
        case "reasoning":
            let text = OpenAIResponsesCodec.reasoningText(item)
            let unwrapped = GatewaySignature.unwrap(item["encrypted_content"]?.string, receivedOn: .openAIResponses)
            guard !text.isEmpty || unwrapped.signature != nil else { return }
            assistant([.thinking(text: text, signature: unwrapped.signature, origin: unwrapped.origin)], opensTurn: true)
        default:
            leave(type)
        }
    }

    private mutating func message(_ item: GatewayJSON) {
        let parts = content(item["content"])
        switch item["role"]?.string ?? "user" {
        case "assistant":
            assistant(parts, opensTurn: true)
        case "system", "developer":
            if messages.isEmpty {
                system += parts
            } else {
                messages.append(GatewayMessage(role: .system, parts: parts))
            }
        default:
            user(parts, isResult: false)
        }
    }

    private mutating func assistant(_ parts: [GatewayPart], opensTurn: Bool) {
        if let last = messages.last, last.role == .assistant, !(opensTurn && last.parts.contains(where: \.isToolCall)) {
            messages[messages.count - 1].parts += parts
        } else {
            messages.append(GatewayMessage(role: .assistant, parts: parts))
        }
    }

    private mutating func user(_ parts: [GatewayPart], isResult: Bool) {
        if let last = messages.last, last.role == .user,
           isResult ? last.parts.last?.isToolResult == true : last.parts.contains(where: \.isToolResult) {
            messages[messages.count - 1].parts += parts
        } else {
            messages.append(GatewayMessage(role: .user, parts: parts))
        }
    }

    private mutating func content(_ value: GatewayJSON?) -> [GatewayPart] {
        switch value {
        case .string(let text)?: return [.text(text)]
        case .array(let parts)?: return parts.compactMap { part($0) }
        case nil, .null?: return []
        case let other?: return [.text(other.text)]
        }
    }

    private mutating func part(_ part: GatewayJSON) -> GatewayPart? {
        let cache = part["cache_control"]
        let type = part["type"]?.string ?? "unknown"
        switch type {
        case "input_text", "output_text", "text":
            return .text(part["text"]?.string ?? "", cache: cache)
        case "refusal":
            return .text(part["refusal"]?.string ?? "", cache: cache)
        case "input_image":
            guard let url = part["image_url"]?.string ?? part["image_url"]?["url"]?.string else {
                leave("input_image without image_url")
                return nil
            }
            return .image(OpenAIResponsesCodec.imageSource(url), cache: cache)
        default:
            leave(type)
            return nil
        }
    }

    private func callID(_ item: GatewayJSON) -> String {
        item["call_id"]?.string ?? item["id"]?.string ?? GatewayIdentifiers.random("call_")
    }

    private mutating func leave(_ type: String) {
        if !leftOut.contains(type) { leftOut.append(type) }
    }
}

private struct OpenAIResponsesInputWriter {
    private(set) var items: [GatewayJSON] = []
    private(set) var notes: [String] = []
    private var content: [GatewayJSON] = []
    private var role = "user"

    mutating func write(_ message: GatewayMessage) {
        role = message.role.rawValue
        for part in message.parts { write(part, assistant: message.role == .assistant) }
        flush()
    }

    private mutating func flush() {
        guard !content.isEmpty else { return }
        items.append(.fields(["type": .string("message"), "role": .string(role), "content": .array(content)]))
        content = []
    }

    private mutating func write(_ part: GatewayPart, assistant: Bool) {
        switch part {
        case .text(let text, let cache):
            let type = assistant ? "output_text" : "input_text"
            content.append(.fields(["type": .string(type), "text": .string(text), "cache_control": cache]))
        case .image(let source, let cache):
            guard !assistant else { return note("left out images in assistant messages") }
            content.append(OpenAIResponsesCodec.imagePart(source, cache: cache))
        case .thinking(let text, let signature, let origin):
            guard origin == .openAIResponses, let signature else {
                return note("left out reasoning that did not come from OpenAI Responses with encrypted content")
            }
            flush()
            let summary: [GatewayJSON] = text.isEmpty ? [] : [.fields(["type": .string("summary_text"), "text": .string(text)])]
            items.append(.fields([
                "type": .string("reasoning"),
                "summary": .array(summary),
                "encrypted_content": .string(signature),
            ]))
        case .redactedThinking:
            note("left out redacted thinking")
        case .toolCall(let id, let name, let arguments, let kind, _):
            flush()
            if kind == .custom {
                items.append(.fields([
                    "type": .string("custom_tool_call"),
                    "call_id": .string(id),
                    "name": .string(name),
                    "input": .string(GatewayTool.customInput(from: arguments)),
                ]))
            } else {
                items.append(.fields([
                    "type": .string("function_call"),
                    "call_id": .string(id),
                    "name": .string(name),
                    "arguments": .string(arguments.isEmpty ? "{}" : arguments),
                ]))
            }
        case .toolResult(let id, let parts, _, let kind, _):
            flush()
            items.append(.fields([
                "type": .string(kind == .custom ? "custom_tool_call_output" : "function_call_output"),
                "call_id": .string(id),
                "output": OpenAIResponsesCodec.resultOutput(parts),
            ]))
        case .opaque(let origin, let item):
            guard origin == .openAIResponses else { return note("left out \(origin.rawValue) items the Responses API cannot hold") }
            flush()
            items.append(item)
        }
    }

    private mutating func note(_ text: String) {
        if !notes.contains(text) { notes.append(text) }
    }
}
