import Foundation

public enum GeminiCodec: GatewayUpstreamCodec {
    public static let wire = GatewayWireProtocol.gemini

    public static func encodeRequest(_ request: GatewayCanonicalRequest, definition: GatewayModelDefinition?) -> GatewayEncodedRequest {
        var encoder = GeminiRequestEncoder()
        let body = encoder.body(for: request, definition: definition)
        return GatewayEncodedRequest(body: body, notes: encoder.notes)
    }

    public static func decodeResponse(_ body: GatewayJSON) throws -> GatewayCanonicalResponse {
        guard let candidate = body["candidates"]?[0] else {
            if let reason = body["promptFeedback"]?["blockReason"]?.string {
                throw GatewayTranslationError.unsupported("Gemini blocked the prompt: \(reason).")
            }
            throw GatewayTranslationError.missing("candidates")
        }
        var parts: [GatewayPart] = []
        var sawToolCall = false
        for part in candidate["content"]?["parts"]?.items ?? [] {
            if let signature = part["thoughtSignature"]?.string {
                parts.append(.thinking(text: "", signature: signature, origin: .gemini))
            }
            guard let decoded = decodedPart(part) else { continue }
            if decoded.isToolCall { sawToolCall = true }
            parts.append(decoded)
        }
        return GatewayCanonicalResponse(
            id: body["responseId"]?.string ?? GatewayIdentifiers.random("resp_"),
            model: body["modelVersion"]?.string ?? "",
            parts: parts,
            stop: stopReason(candidate["finishReason"]?.string, sawToolCall: sawToolCall),
            usage: usage(body["usageMetadata"])
        )
    }

    public static func makeStreamDecoder() -> any GatewayStreamDecoder {
        GeminiStreamDecoder()
    }

    public static func decodeError(status: Int, body: Data) -> GatewayUpstreamError {
        let json = GatewayJSON.parse(body)
        let object = json?.items?.first ?? json
        if let error = object?["error"], let message = error["message"]?.string {
            return GatewayUpstreamError(status: status, kind: error["status"]?.string ?? "error", message: message)
        }
        let text = String(decoding: body, as: UTF8.self)
        return GatewayUpstreamError(status: status, kind: "error", message: String(text.prefix(2_000)))
    }

    static func decodedPart(_ part: GatewayJSON) -> GatewayPart? {
        if let call = part["functionCall"] {
            return .toolCall(
                id: call["id"]?.string ?? GatewayIdentifiers.random("call_"),
                name: call["name"]?.string ?? "",
                arguments: call["args"]?.text ?? "{}"
            )
        }
        if let text = part["text"]?.string {
            guard !text.isEmpty else { return nil }
            return part["thought"]?.bool == true ? .thinking(text: text, signature: nil, origin: .gemini) : .text(text)
        }
        if let inline = part["inlineData"], let data = inline["data"]?.string {
            return .image(.base64(mediaType: inline["mimeType"]?.string ?? "application/octet-stream", data: data))
        }
        if let uri = part["fileData"]?["fileUri"]?.string {
            return .image(.url(uri))
        }
        let rest = part.removing(["thoughtSignature"])
        guard rest.members?.isEmpty == false else { return nil }
        return .opaque(origin: .gemini, rest)
    }

    static func stopReason(_ raw: String?, sawToolCall: Bool) -> GatewayStopReason {
        if sawToolCall { return .toolUse }
        switch raw ?? "STOP" {
        case "STOP": return .endTurn
        case "MAX_TOKENS": return .maxTokens
        case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY": return .refusal
        case let other: return .other(other)
        }
    }

    static func usage(_ metadata: GatewayJSON?) -> GatewayUsage {
        let prompt = metadata?["promptTokenCount"]?.int ?? 0
        let cached = metadata?["cachedContentTokenCount"]?.int ?? 0
        let candidates = metadata?["candidatesTokenCount"]?.int ?? 0
        let thoughts = metadata?["thoughtsTokenCount"]?.int ?? 0
        return GatewayUsage(
            freshInput: max(0, prompt - cached),
            cacheRead: cached,
            output: candidates + thoughts,
            reasoning: thoughts
        )
    }
}

struct GeminiStreamDecoder: GatewayStreamDecoder {
    private var started = false
    private var nextToolIndex = 0
    private var sawToolCall = false

    mutating func decode(_ event: ServerSentEvent) -> [GatewayStreamEvent] {
        guard let parsed = GatewayJSON.parse(event.data) else { return [] }
        let json = parsed.items?.first ?? parsed
        if let error = json["error"] {
            return [.failure(
                status: error["code"]?.int ?? 500,
                kind: error["status"]?.string ?? "error",
                message: error["message"]?.string ?? error.text
            )]
        }
        guard event.event != "ping", json["type"]?.string != "ping",
              !(json["candidates"]?.items ?? []).isEmpty || json["usageMetadata"]?.members != nil
                || json["promptFeedback"]?.members != nil else { return [] }
        var out: [GatewayStreamEvent] = []
        if !started {
            started = true
            out.append(.start(
                id: json["responseId"]?.string ?? GatewayIdentifiers.random("resp_"),
                model: json["modelVersion"]?.string ?? ""
            ))
        }
        let candidate = json["candidates"]?[0]
        if candidate == nil, let reason = json["promptFeedback"]?["blockReason"]?.string {
            out.append(.failure(status: 400, kind: reason, message: "Gemini blocked the prompt: \(reason)."))
            return out
        }
        for part in candidate?["content"]?["parts"]?.items ?? [] {
            out += events(for: part)
        }
        if let metadata = json["usageMetadata"] {
            out.append(.usage(GeminiCodec.usage(metadata)))
        }
        if let reason = candidate?["finishReason"]?.string {
            out.append(.finish(GeminiCodec.stopReason(reason, sawToolCall: sawToolCall)))
        }
        return out
    }

    mutating func finish() -> [GatewayStreamEvent] {
        []
    }

    private mutating func events(for part: GatewayJSON) -> [GatewayStreamEvent] {
        var out: [GatewayStreamEvent] = []
        if let signature = part["thoughtSignature"]?.string {
            out.append(.thinkingSignature(signature))
        }
        if let call = part["functionCall"] {
            let index = nextToolIndex
            nextToolIndex += 1
            sawToolCall = true
            out.append(.toolCallStart(
                index: index,
                id: call["id"]?.string ?? GatewayIdentifiers.random("call_"),
                name: call["name"]?.string ?? ""
            ))
            out.append(.toolCallDelta(index: index, arguments: call["args"]?.text ?? "{}"))
        } else if let text = part["text"]?.string, !text.isEmpty {
            out.append(part["thought"]?.bool == true ? .thinkingDelta(text) : .textDelta(text))
        }
        return out
    }
}

struct GeminiRequestEncoder {
    private(set) var notes: [String] = []
    private var contents: [(role: String, parts: [GatewayJSON])] = []
    private var toolNames: [String: String] = [:]

    mutating func body(for request: GatewayCanonicalRequest, definition: GatewayModelDefinition?) -> GatewayJSON {
        let system = systemInstruction(request.system)
        for message in request.messages {
            add(message)
        }
        let tools = tools(request.tools)
        let toolConfig = request.tools.isEmpty ? nil : request.toolChoice.map(Self.toolConfig)
        if request.parallelToolCalls == false {
            note("parallel_tool_calls cannot be turned off on Gemini")
        }
        let generation = generationConfig(request, definition: definition)
        return .fields([
            "systemInstruction": system,
            "contents": .array(contents.map { .fields(["role": .string($0.role), "parts": .array($0.parts)]) }),
            "tools": tools,
            "toolConfig": toolConfig,
            "generationConfig": generation,
        ])
    }

    private mutating func note(_ text: String) {
        if !notes.contains(text) { notes.append(text) }
    }

    private mutating func noteCache(_ cache: GatewayJSON?) {
        if cache != nil { note("cache_control markers are not sent to Gemini, which caches implicitly") }
    }

    private mutating func systemInstruction(_ parts: [GatewayPart]) -> GatewayJSON? {
        var texts: [GatewayJSON] = []
        for part in parts {
            if case .text(let text, let cache) = part {
                noteCache(cache)
                texts.append(.fields(["text": .string(text)]))
            } else {
                note("a system prompt part that is not text is not sent to Gemini")
            }
        }
        return texts.isEmpty ? nil : .fields(["parts": .array(texts)])
    }

    private mutating func add(_ message: GatewayMessage) {
        let role: String
        switch message.role {
        case .assistant:
            role = "model"
        case .user:
            role = "user"
        case .system:
            role = "user"
            note("a system message inside the conversation is sent to Gemini as a user turn")
        }
        var parts: [GatewayJSON] = []
        var signature: String?
        for part in message.parts {
            if case .thinking(_, let value?, .gemini) = part, !value.isEmpty {
                signature = value
                continue
            }
            let encoded = encode(part)
            guard let first = encoded.first else { continue }
            if let pending = signature {
                parts.append(first.setting("thoughtSignature", to: .string(pending)))
                signature = nil
            } else {
                parts.append(first)
            }
            parts += encoded.dropFirst()
        }
        if let signature {
            parts.append(.fields(["text": .string(""), "thoughtSignature": .string(signature)]))
        }
        guard !parts.isEmpty else { return }
        if contents.last?.role == role {
            contents[contents.count - 1].parts += parts
        } else {
            contents.append((role, parts))
        }
    }

    private mutating func encode(_ part: GatewayPart) -> [GatewayJSON] {
        switch part {
        case .text(let text, let cache):
            noteCache(cache)
            return [.fields(["text": .string(text)])]
        case .image(let source, let cache):
            noteCache(cache)
            return [Self.image(source)]
        case .thinking(_, _, let origin):
            if origin != .gemini { note("thinking from another protocol is not sent to Gemini") }
            return []
        case .redactedThinking:
            note("thinking from another protocol is not sent to Gemini")
            return []
        case .toolCall(let id, let name, let arguments, _, let cache):
            noteCache(cache)
            toolNames[id] = name
            return [.fields(["functionCall": .fields(["name": .string(name), "args": args(arguments), "id": .string(id)])])]
        case .toolResult(let id, let content, let isError, _, let cache):
            noteCache(cache)
            return toolResult(id: id, content: content, isError: isError)
        case .opaque(let origin, let json):
            guard origin == .gemini else {
                note("an item from another protocol is not sent to Gemini")
                return []
            }
            return [json]
        }
    }

    private mutating func args(_ arguments: String) -> GatewayJSON {
        if arguments.isEmpty { return .object([]) }
        if let parsed = GatewayJSON.parse(arguments), parsed.members != nil { return parsed }
        note("tool call arguments that are not a JSON object are sent to Gemini as {}")
        return .object([])
    }

    private mutating func toolResult(id: String, content: [GatewayPart], isError: Bool) -> [GatewayJSON] {
        let name: String
        if let known = toolNames[id] {
            name = known
        } else {
            name = id
            note("a tool result whose call is not in the conversation is sent to Gemini under its call id")
        }
        var texts: [String] = []
        var images: [GatewayJSON] = []
        for item in content {
            switch item {
            case .text(let text, let cache):
                noteCache(cache)
                texts.append(text)
            case .image(let source, let cache):
                noteCache(cache)
                images.append(Self.image(source))
                note("images inside a tool result are sent to Gemini as parts after the function response")
            default:
                note("a tool result part that is not text or an image is not sent to Gemini")
            }
        }
        let response = GatewayJSON.object([GatewayJSONField(isError ? "error" : "output", .string(texts.joined(separator: "\n")))])
        let call = GatewayJSON.fields(["functionResponse": .fields(["name": .string(name), "id": .string(id), "response": response])])
        return [call] + images
    }

    private static func image(_ source: GatewayImageSource) -> GatewayJSON {
        switch source {
        case .base64(let mediaType, let data):
            return inline(mediaType: mediaType, data: data)
        case .url(let url):
            if url.hasPrefix("data:"), let comma = url.firstIndex(of: ","),
               url[..<comma].hasSuffix(";base64") {
                let header = url[url.index(url.startIndex, offsetBy: 5) ..< comma].dropLast(";base64".count)
                return inline(mediaType: String(header), data: String(url[url.index(after: comma)...]))
            }
            return .fields(["fileData": .fields(["fileUri": .string(url)])])
        }
    }

    private static func inline(mediaType: String, data: String) -> GatewayJSON {
        .fields(["inlineData": .fields(["mimeType": .string(mediaType), "data": .string(data)])])
    }

    private mutating func tools(_ tools: [GatewayTool]) -> GatewayJSON? {
        guard !tools.isEmpty else { return nil }
        var declarations: [GatewayJSON] = []
        for tool in tools {
            noteCache(tool.cache)
            if tool.strict == true { note("strict tool schemas are not enforced by Gemini") }
            declarations.append(.fields([
                "name": .string(tool.name),
                "description": tool.description.map(GatewayJSON.string),
                "parametersJsonSchema": tool.schema,
            ]))
        }
        return .array([.fields(["functionDeclarations": .array(declarations)])])
    }

    private static func toolConfig(_ choice: GatewayToolChoice) -> GatewayJSON {
        let mode: String
        var allowed: GatewayJSON?
        switch choice {
        case .automatic:
            mode = "AUTO"
        case .required:
            mode = "ANY"
        case .none:
            mode = "NONE"
        case .tool(let name):
            mode = "ANY"
            allowed = .array([.string(name)])
        }
        return .fields(["functionCallingConfig": .fields(["mode": .string(mode), "allowedFunctionNames": allowed])])
    }

    private mutating func generationConfig(_ request: GatewayCanonicalRequest, definition: GatewayModelDefinition?) -> GatewayJSON? {
        let thinking = thinkingConfig(request.reasoning, definition: definition)
        let config = GatewayJSON.fields([
            "maxOutputTokens": request.maxOutputTokens.map(GatewayJSON.integer),
            "temperature": request.temperature.map(GatewayJSON.decimal),
            "topP": request.topP.map(GatewayJSON.decimal),
            "stopSequences": request.stop.isEmpty ? nil : .array(request.stop.map(GatewayJSON.string)),
            "thinkingConfig": thinking,
        ])
        return config.members?.isEmpty == false ? config : nil
    }

    private mutating func thinkingConfig(_ reasoning: GatewayReasoning?, definition: GatewayModelDefinition?) -> GatewayJSON? {
        guard let reasoning else { return nil }
        guard definition?.supportsReasoning != false else {
            note("reasoning is not sent to Gemini because the model is marked as not supporting it")
            return nil
        }
        if let budget = reasoning.budgetTokens {
            return .fields(["includeThoughts": .bool(true), "thinkingBudget": .integer(budget)])
        }
        guard let effort = reasoning.effort?.lowercased() else {
            return .fields(["includeThoughts": .bool(true)])
        }
        let level: String
        switch effort {
        case "none", "off":
            return .fields(["thinkingBudget": .integer(0)])
        case "minimal", "low":
            level = "low"
        case "medium":
            level = "medium"
        case "high", "xhigh", "max":
            level = "high"
        default:
            note("reasoning effort \(effort) has no Gemini thinking level, so the model's default is used")
            return .fields(["includeThoughts": .bool(true)])
        }
        return .fields(["includeThoughts": .bool(true), "thinkingLevel": .string(level)])
    }
}
