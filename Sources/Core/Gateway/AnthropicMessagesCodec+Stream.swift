import Foundation

public struct AnthropicMessagesStreamDecoder: GatewayStreamDecoder {
    private enum Block {
        case text
        case thinking
        case tool(Int)
        case ignored
    }

    private var blocks: [Int: Block] = [:]
    private var tools = 0

    public init() {}

    public mutating func decode(_ event: ServerSentEvent) -> [GatewayStreamEvent] {
        guard event.event != "ping", let json = GatewayJSON.parse(event.data), json.members != nil else { return [] }
        switch json["type"]?.string ?? event.event {
        case "message_start":
            let message = json["message"]
            var out: [GatewayStreamEvent] = [.start(
                id: message?["id"]?.string ?? GatewayIdentifiers.random("msg_"),
                model: message?["model"]?.string ?? ""
            )]
            if let usage = message?["usage"], usage.members != nil { out.append(.usage(AnthropicMessagesCodec.usage(usage))) }
            return out
        case "content_block_start":
            guard let index = json["index"]?.int, let block = json["content_block"] else { return [] }
            return start(block, at: index)
        case "content_block_delta":
            guard let index = json["index"]?.int, let delta = json["delta"], let block = blocks[index] else { return [] }
            return self.delta(delta, in: block)
        case "message_delta":
            var out: [GatewayStreamEvent] = []
            if let usage = json["usage"], usage.members != nil { out.append(.usage(AnthropicMessagesCodec.usage(usage))) }
            if let reason = json["delta"]?["stop_reason"]?.string {
                out.append(.finish(AnthropicMessagesCodec.stopReason(reason, sequence: json["delta"]?["stop_sequence"]?.string)))
            }
            return out
        case "error":
            let kind = json["error"]?["type"]?.string ?? "api_error"
            return [.failure(
                status: AnthropicMessagesCodec.status(forErrorKind: kind),
                kind: kind,
                message: json["error"]?["message"]?.string ?? ""
            )]
        default:
            return []
        }
    }

    public mutating func finish() -> [GatewayStreamEvent] { [] }

    private mutating func start(_ block: GatewayJSON, at index: Int) -> [GatewayStreamEvent] {
        switch block["type"]?.string {
        case "text":
            blocks[index] = .text
            let text = block["text"]?.string ?? ""
            return text.isEmpty ? [] : [.textDelta(text)]
        case "thinking":
            blocks[index] = .thinking
            var out: [GatewayStreamEvent] = []
            if let text = block["thinking"]?.string, !text.isEmpty { out.append(.thinkingDelta(text)) }
            if let signature = block["signature"]?.string, !signature.isEmpty { out.append(.thinkingSignature(signature)) }
            return out
        case "redacted_thinking":
            blocks[index] = .ignored
            return block["data"]?.string.map { [.redactedThinking($0)] } ?? []
        case "tool_use":
            let tool = tools
            tools += 1
            blocks[index] = .tool(tool)
            var out: [GatewayStreamEvent] = [.toolCallStart(
                index: tool,
                id: block["id"]?.string ?? GatewayIdentifiers.random("toolu_"),
                name: block["name"]?.string ?? ""
            )]
            if let input = block["input"], input.members?.isEmpty == false {
                out.append(.toolCallDelta(index: tool, arguments: input.text))
            }
            return out
        default:
            blocks[index] = .ignored
            return []
        }
    }

    private func delta(_ delta: GatewayJSON, in block: Block) -> [GatewayStreamEvent] {
        switch (block, delta["type"]?.string) {
        case (.text, "text_delta"):
            delta["text"]?.string.map { [.textDelta($0)] } ?? []
        case (.thinking, "thinking_delta"):
            delta["thinking"]?.string.map { [.thinkingDelta($0)] } ?? []
        case (.thinking, "signature_delta"):
            delta["signature"]?.string.map { [.thinkingSignature($0)] } ?? []
        case (.tool(let tool), "input_json_delta"):
            delta["partial_json"]?.string.flatMap { $0.isEmpty ? nil : [.toolCallDelta(index: tool, arguments: $0)] } ?? []
        default:
            []
        }
    }
}

public struct AnthropicMessagesStreamEncoder: GatewayStreamEncoder {
    private enum Open: Equatable {
        case none
        case text
        case thinking
        case tool(Int)
    }

    private struct PendingTool {
        var toolUseID: String
        var name: String
        var arguments: String
    }

    private let fallbackModel: String
    private let origin: GatewayWireProtocol
    private var started = false
    private var ended = false
    private var open: Open = .none
    private var index = 0
    private var signature = ""
    private var streamed: Set<Int> = []
    private var pending: [Int: PendingTool] = [:]
    private var pendingOrder: [Int] = []
    private var usage = GatewayUsage()
    private var stop: GatewayStopReason?

    public init(request: GatewayCanonicalRequest, origin: GatewayWireProtocol = .anthropicMessages) {
        fallbackModel = request.model
        self.origin = origin
    }

    public mutating func encode(_ event: GatewayStreamEvent) -> [ServerSentEvent] {
        guard !ended else { return [] }
        if case .failure(let status, let kind, let message) = event {
            ended = true
            return [Self.sse(AnthropicMessagesCodec.encodeError(GatewayUpstreamError(status: status, kind: kind, message: message)))]
        }
        var out = begin(with: event)
        switch event {
        case .textDelta(let text) where !text.isEmpty:
            out += openBlock(.text)
            out.append(delta(.fields(["type": .string("text_delta"), "text": .string(text)])))
        case .thinkingDelta(let text) where !text.isEmpty:
            out += openBlock(.thinking)
            out.append(delta(.fields(["type": .string("thinking_delta"), "thinking": .string(text)])))
        case .thinkingSignature(let value):
            out += openBlock(.thinking)
            signature += value
        case .redactedThinking(let data):
            out += close()
            out.append(startBlock(.fields([
                "type": .string("redacted_thinking"),
                "data": .string(GatewaySignature.wrap(data, origin: origin, for: AnthropicMessagesCodec.wire)),
            ])))
            out.append(stopBlock())
        case .toolCallStart(let tool, let id, let name):
            out += startTool(tool, id: id, name: name)
        case .toolCallDelta(let tool, let arguments) where !arguments.isEmpty:
            out += appendTool(tool, arguments: arguments)
        case .usage(let later):
            usage = usage.merging(later)
        case .finish(let reason):
            stop = reason
        default:
            break
        }
        return out
    }

    public mutating func finish() -> [ServerSentEvent] {
        guard !ended else { return [] }
        ended = true
        var out = begin(with: nil)
        out += close()
        for tool in pendingOrder {
            guard let call = pending[tool] else { continue }
            out.append(startBlock(Self.toolBlock(id: call.toolUseID, name: call.name)))
            if !call.arguments.isEmpty { out.append(delta(Self.inputDelta(call.arguments))) }
            out.append(stopBlock())
            streamed.insert(tool)
        }
        pending = [:]
        pendingOrder = []
        let reason = AnthropicMessagesCodec.wireStopReason(stop ?? (streamed.isEmpty ? .endTurn : .toolUse))
        out.append(Self.sse(.fields([
            "type": .string("message_delta"),
            "delta": .fields([
                "stop_reason": .string(reason.reason),
                "stop_sequence": reason.sequence.map(GatewayJSON.string) ?? .null,
            ]),
            "usage": AnthropicMessagesCodec.usageJSON(usage),
        ])))
        out.append(Self.sse(.fields(["type": .string("message_stop")])))
        return out
    }

    private mutating func begin(with event: GatewayStreamEvent?) -> [ServerSentEvent] {
        guard !started else { return [] }
        started = true
        var id = GatewayIdentifiers.random("msg_")
        var model = fallbackModel
        if case .start(let given, let givenModel)? = event {
            if !given.isEmpty { id = given }
            if !givenModel.isEmpty { model = givenModel }
        }
        return [Self.sse(.fields([
            "type": .string("message_start"),
            "message": .fields([
                "id": .string(id),
                "type": .string("message"),
                "role": .string("assistant"),
                "model": .string(model),
                "content": .array([]),
                "stop_reason": .null,
                "stop_sequence": .null,
                "usage": AnthropicMessagesCodec.usageJSON(GatewayUsage()),
            ]),
        ]))]
    }

    private mutating func startTool(_ tool: Int, id: String, name: String) -> [ServerSentEvent] {
        if pending[tool] != nil {
            pending[tool]?.toolUseID = id
            pending[tool]?.name = name
            return []
        }
        guard !streamed.contains(tool) else { return [] }
        if case .tool = open {
            pending[tool] = PendingTool(toolUseID: id, name: name, arguments: "")
            pendingOrder.append(tool)
            return []
        }
        var out = close()
        out.append(startBlock(Self.toolBlock(id: id, name: name)))
        open = .tool(tool)
        streamed.insert(tool)
        return out
    }

    private mutating func appendTool(_ tool: Int, arguments: String) -> [ServerSentEvent] {
        if open == .tool(tool) { return [delta(Self.inputDelta(arguments))] }
        if pending[tool] != nil {
            pending[tool]?.arguments += arguments
        } else if !streamed.contains(tool) {
            pending[tool] = PendingTool(toolUseID: GatewayIdentifiers.random("toolu_"), name: "", arguments: arguments)
            pendingOrder.append(tool)
        }
        return []
    }

    private mutating func openBlock(_ kind: Open) -> [ServerSentEvent] {
        guard open != kind else { return [] }
        var out = close()
        let block: GatewayJSON = kind == .thinking
            ? .fields(["type": .string("thinking"), "thinking": .string(""), "signature": .string("")])
            : .fields(["type": .string("text"), "text": .string("")])
        out.append(startBlock(block))
        open = kind
        return out
    }

    private mutating func close() -> [ServerSentEvent] {
        guard open != .none else { return [] }
        var out: [ServerSentEvent] = []
        if open == .thinking {
            let wrapped = GatewaySignature.wrap(signature.isEmpty ? nil : signature, origin: origin, for: AnthropicMessagesCodec.wire)
            out.append(delta(.fields(["type": .string("signature_delta"), "signature": .string(wrapped)])))
            signature = ""
        }
        out.append(stopBlock())
        open = .none
        return out
    }

    private func startBlock(_ block: GatewayJSON) -> ServerSentEvent {
        Self.sse(.fields(["type": .string("content_block_start"), "index": .integer(index), "content_block": block]))
    }

    private mutating func stopBlock() -> ServerSentEvent {
        defer { index += 1 }
        return Self.sse(.fields(["type": .string("content_block_stop"), "index": .integer(index)]))
    }

    private func delta(_ delta: GatewayJSON) -> ServerSentEvent {
        Self.sse(.fields(["type": .string("content_block_delta"), "index": .integer(index), "delta": delta]))
    }

    private static func toolBlock(id: String, name: String) -> GatewayJSON {
        .fields(["type": .string("tool_use"), "id": .string(id), "name": .string(name), "input": .object([])])
    }

    private static func inputDelta(_ arguments: String) -> GatewayJSON {
        .fields(["type": .string("input_json_delta"), "partial_json": .string(arguments)])
    }

    private static func sse(_ json: GatewayJSON) -> ServerSentEvent {
        ServerSentEvent(event: json["type"]?.string, data: json.text)
    }
}
