import Foundation

extension OpenAIResponsesCodec {
    public static func makeStreamDecoder() -> any GatewayStreamDecoder {
        OpenAIResponsesStreamDecoder()
    }

    public static func makeStreamEncoder(request: GatewayCanonicalRequest) -> any GatewayStreamEncoder {
        OpenAIResponsesStreamEncoder(request: request)
    }

    public static func makeStreamEncoder(request: GatewayCanonicalRequest, origin: GatewayWireProtocol) -> any GatewayStreamEncoder {
        OpenAIResponsesStreamEncoder(request: request, origin: origin)
    }
}

public struct OpenAIResponsesStreamDecoder: GatewayStreamDecoder {
    private struct Call {
        var index: Int
        var custom: Bool
        var sawArguments = false
        var input = ""
    }

    private var started = false
    private var calls: [Int: Call] = [:]
    private var outputIndexes: [String: Int] = [:]
    private var streamed: Set<Int> = []
    private var refused = false

    public init() {}

    public mutating func decode(_ event: ServerSentEvent) -> [GatewayStreamEvent] {
        guard event.event != "ping", let json = GatewayJSON.parse(event.data), let type = json["type"]?.string ?? event.event else {
            return []
        }
        var out: [GatewayStreamEvent] = []
        let index = json["output_index"]?.int ?? json["item_id"]?.string.flatMap { outputIndexes[$0] }
        switch type {
        case "response.created", "response.in_progress":
            begin(json["response"], into: &out)
        case "response.output_text.delta", "response.refusal.delta":
            begin(nil, into: &out)
            if type == "response.refusal.delta" { refused = true }
            if let index { streamed.insert(index) }
            if let delta = json["delta"]?.string { out.append(.textDelta(delta)) }
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            begin(nil, into: &out)
            if let index { streamed.insert(index) }
            if let delta = json["delta"]?.string { out.append(.thinkingDelta(delta)) }
        case "response.reasoning_summary_part.added":
            if let index, streamed.contains(index), (json["summary_index"]?.int ?? 0) > 0 { out.append(.thinkingDelta("\n\n")) }
        case "response.output_item.added":
            begin(nil, into: &out)
            if let item = json["item"], let index { added(item, at: index, into: &out) }
        case "response.function_call_arguments.delta":
            guard let index, let call = calls[index], !call.custom, let delta = json["delta"]?.string else { break }
            calls[index]?.sawArguments = true
            out.append(.toolCallDelta(index: call.index, arguments: delta))
        case "response.function_call_arguments.done":
            guard let index, let call = calls[index], !call.custom, !call.sawArguments else { break }
            calls[index]?.sawArguments = true
            if let arguments = json["arguments"]?.string, !arguments.isEmpty {
                out.append(.toolCallDelta(index: call.index, arguments: arguments))
            }
        case "response.custom_tool_call_input.delta":
            guard let index, calls[index]?.custom == true else { break }
            calls[index]?.input += json["delta"]?.string ?? ""
        case "response.custom_tool_call_input.done":
            if let index { finishCustom(at: index, input: json["input"]?.string, into: &out) }
        case "response.output_item.done":
            begin(nil, into: &out)
            if let item = json["item"], let index { done(item, at: index, into: &out) }
        case "response.completed", "response.incomplete":
            let response = json["response"]
            begin(response, into: &out)
            if let usage = response?["usage"], !usage.isNull { out.append(.usage(OpenAIResponsesCodec.decodeUsage(usage))) }
            out.append(.finish(OpenAIResponsesCodec.stopReason(
                status: response?["status"]?.string ?? (type == "response.incomplete" ? "incomplete" : "completed"),
                incomplete: response?["incomplete_details"]?["reason"]?.string,
                hasCall: !calls.isEmpty,
                refused: refused
            )))
        case "response.failed":
            out.append(failure(json["response"]?["error"]))
        case "error":
            out.append(failure(json["error"] ?? json))
        default:
            break
        }
        return out
    }

    public mutating func finish() -> [GatewayStreamEvent] {
        []
    }

    private mutating func begin(_ response: GatewayJSON?, into out: inout [GatewayStreamEvent]) {
        guard !started else { return }
        started = true
        out.append(.start(
            id: response?["id"]?.string ?? GatewayIdentifiers.random("resp_"),
            model: response?["model"]?.string ?? ""
        ))
    }

    private mutating func added(_ item: GatewayJSON, at index: Int, into out: inout [GatewayStreamEvent]) {
        if let id = item["id"]?.string { outputIndexes[id] = index }
        let type = item["type"]?.string
        guard type == "function_call" || type == "custom_tool_call", calls[index] == nil else { return }
        calls[index] = Call(index: calls.count, custom: type == "custom_tool_call")
        out.append(.toolCallStart(
            index: calls.count - 1,
            id: item["call_id"]?.string ?? item["id"]?.string ?? GatewayIdentifiers.random("call_"),
            name: item["name"]?.string ?? ""
        ))
    }

    private mutating func done(_ item: GatewayJSON, at index: Int, into out: inout [GatewayStreamEvent]) {
        switch item["type"]?.string {
        case "reasoning":
            let text = OpenAIResponsesCodec.reasoningText(item)
            if !streamed.contains(index), !text.isEmpty { out.append(.thinkingDelta(text)) }
            if let signature = item["encrypted_content"]?.string, !signature.isEmpty { out.append(.thinkingSignature(signature)) }
        case "message":
            guard !streamed.contains(index) else { return }
            for part in item["content"]?.items ?? [] {
                if part["type"]?.string == "refusal" {
                    refused = true
                    out.append(.textDelta(part["refusal"]?.string ?? ""))
                } else if let text = part["text"]?.string, !text.isEmpty {
                    out.append(.textDelta(text))
                }
            }
        case "function_call":
            added(item, at: index, into: &out)
            guard let call = calls[index], !call.sawArguments else { return }
            calls[index]?.sawArguments = true
            let arguments = OpenAIResponsesCodec.arguments(item["arguments"])
            if !arguments.isEmpty { out.append(.toolCallDelta(index: call.index, arguments: arguments)) }
        case "custom_tool_call":
            added(item, at: index, into: &out)
            finishCustom(at: index, input: item["input"]?.string, into: &out)
        default:
            break
        }
    }

    private mutating func finishCustom(at index: Int, input: String?, into out: inout [GatewayStreamEvent]) {
        guard let call = calls[index], call.custom, !call.sawArguments else { return }
        calls[index]?.sawArguments = true
        out.append(.toolCallDelta(index: call.index, arguments: GatewayTool.customArguments(input ?? call.input)))
    }

    private func failure(_ error: GatewayJSON?) -> GatewayStreamEvent {
        let code = error?["code"]?.string ?? error?["type"]?.string
        return .failure(
            status: OpenAIResponsesCodec.status(forCode: code),
            kind: code ?? "server_error",
            message: error?["message"]?.string ?? "The upstream response failed."
        )
    }
}

public struct OpenAIResponsesStreamEncoder: GatewayStreamEncoder {
    private struct TextItem {
        var outputIndex: Int
        var itemKey: String
        var text = ""
    }

    private struct ReasoningItem {
        var outputIndex: Int
        var itemKey: String
        var text = ""
        var signature: String?
        var hasPart = false
    }

    private struct ToolItem {
        var outputIndex: Int
        var itemKey: String
        var callKey: String
        var name: String
        var custom: Bool
        var arguments = ""
    }

    private let customTools: Set<String>
    private let origin: GatewayWireProtocol
    private let createdAt: Int
    private var id = ""
    private var model: String
    private var sequence = 0
    private var started = false
    private var ended = false
    private var nextOutputIndex = 0
    private var closed: [Int: GatewayJSON] = [:]
    private var text: TextItem?
    private var reasoning: ReasoningItem?
    private var tools: [Int: ToolItem] = [:]
    private var toolOrder: [Int] = []
    private var usage = GatewayUsage()
    private var stop: GatewayStopReason = .endTurn

    public init(request: GatewayCanonicalRequest, origin: GatewayWireProtocol = .openAIResponses) {
        customTools = request.customToolNames
        self.origin = origin
        model = request.model
        createdAt = Int(Date().timeIntervalSince1970)
    }

    public mutating func encode(_ event: GatewayStreamEvent) -> [ServerSentEvent] {
        guard !ended else { return [] }
        var out: [ServerSentEvent] = []
        if case .start(let id, let model) = event, !started {
            if !id.isEmpty { self.id = OpenAIResponsesCodec.responseID(id) }
            if !model.isEmpty { self.model = model }
        }
        begin(&out)
        switch event {
        case .start, .redactedThinking:
            break
        case .textDelta(let delta):
            openText(&out)
            guard let item = text else { break }
            text?.text += delta
            emit("response.output_text.delta", [
                "item_id": .string(item.itemKey),
                "output_index": .integer(item.outputIndex),
                "content_index": .integer(0),
                "delta": .string(delta),
            ], into: &out)
        case .thinkingDelta(let delta):
            openReasoning(&out)
            openSummaryPart(&out)
            guard let item = reasoning else { break }
            reasoning?.text += delta
            emit("response.reasoning_summary_text.delta", [
                "item_id": .string(item.itemKey),
                "output_index": .integer(item.outputIndex),
                "summary_index": .integer(0),
                "delta": .string(delta),
            ], into: &out)
        case .thinkingSignature(let signature):
            openReasoning(&out)
            let earlier = reasoning?.signature ?? ""
            reasoning?.signature = earlier + signature
        case .toolCallStart(let index, let callID, let name):
            openTool(index: index, callID: callID, name: name, into: &out)
        case .toolCallDelta(let index, let arguments):
            if tools[index] == nil { openTool(index: index, callID: GatewayIdentifiers.random("call_"), name: "", into: &out) }
            guard let item = tools[index] else { break }
            tools[index]?.arguments += arguments
            guard !item.custom else { break }
            emit("response.function_call_arguments.delta", [
                "item_id": .string(item.itemKey),
                "output_index": .integer(item.outputIndex),
                "delta": .string(arguments),
            ], into: &out)
        case .usage(let later):
            usage = usage.merging(later)
        case .finish(let reason):
            stop = reason
        case .failure(_, let kind, let message):
            ended = true
            let error = GatewayJSON.fields(["code": .string(kind), "message": .string(message)])
            emit("response.failed", ["response": response(status: "failed", error: error)], into: &out)
        }
        return out
    }

    public mutating func finish() -> [ServerSentEvent] {
        guard !ended else { return [] }
        var out: [ServerSentEvent] = []
        begin(&out)
        ended = true
        closeText(&out)
        closeReasoning(&out)
        for index in toolOrder { closeTool(index, into: &out) }
        let incomplete = stop == .maxTokens
        emit(incomplete ? "response.incomplete" : "response.completed", [
            "response": response(status: incomplete ? "incomplete" : "completed", incompleteReason: incomplete ? "max_output_tokens" : nil),
        ], into: &out)
        return out
    }

    private func response(status: String, incompleteReason: String? = nil, error: GatewayJSON? = nil) -> GatewayJSON {
        let finished = status != "in_progress"
        return OpenAIResponsesCodec.responseObject(
            id: id,
            model: model,
            createdAt: createdAt,
            status: status,
            items: finished ? closed.keys.sorted().compactMap { closed[$0] } : [],
            usage: finished ? usage : nil,
            incompleteReason: incompleteReason,
            error: error
        )
    }

    private mutating func emit(_ type: String, _ fields: KeyValuePairs<String, GatewayJSON?>, into out: inout [ServerSentEvent]) {
        let body = GatewayJSON.object(
            [GatewayJSONField("type", .string(type)), GatewayJSONField("sequence_number", .integer(sequence))]
                + (GatewayJSON.fields(fields).members ?? [])
        )
        sequence += 1
        out.append(ServerSentEvent(event: type, data: body.text))
    }

    private mutating func begin(_ out: inout [ServerSentEvent]) {
        guard !started else { return }
        started = true
        if id.isEmpty { id = GatewayIdentifiers.random("resp_") }
        let pending = response(status: "in_progress")
        emit("response.created", ["response": pending], into: &out)
        emit("response.in_progress", ["response": pending], into: &out)
    }

    private mutating func claimOutputIndex() -> Int {
        defer { nextOutputIndex += 1 }
        return nextOutputIndex
    }

    private mutating func openText(_ out: inout [ServerSentEvent]) {
        closeReasoning(&out)
        guard text == nil else { return }
        let item = TextItem(outputIndex: claimOutputIndex(), itemKey: GatewayIdentifiers.random("msg_"))
        text = item
        emit("response.output_item.added", [
            "output_index": .integer(item.outputIndex),
            "item": OpenAIResponsesCodec.messageItem(id: item.itemKey, status: "in_progress", content: []),
        ], into: &out)
        emit("response.content_part.added", [
            "item_id": .string(item.itemKey),
            "output_index": .integer(item.outputIndex),
            "content_index": .integer(0),
            "part": OpenAIResponsesCodec.outputTextPart(""),
        ], into: &out)
    }

    private mutating func closeText(_ out: inout [ServerSentEvent]) {
        guard let item = text else { return }
        text = nil
        let part = OpenAIResponsesCodec.outputTextPart(item.text)
        emit("response.output_text.done", [
            "item_id": .string(item.itemKey),
            "output_index": .integer(item.outputIndex),
            "content_index": .integer(0),
            "text": .string(item.text),
        ], into: &out)
        emit("response.content_part.done", [
            "item_id": .string(item.itemKey),
            "output_index": .integer(item.outputIndex),
            "content_index": .integer(0),
            "part": part,
        ], into: &out)
        close(item.outputIndex, OpenAIResponsesCodec.messageItem(id: item.itemKey, status: "completed", content: [part]), into: &out)
    }

    private mutating func openReasoning(_ out: inout [ServerSentEvent]) {
        closeText(&out)
        guard reasoning == nil else { return }
        let item = ReasoningItem(outputIndex: claimOutputIndex(), itemKey: GatewayIdentifiers.random("rs_"))
        reasoning = item
        emit("response.output_item.added", [
            "output_index": .integer(item.outputIndex),
            "item": OpenAIResponsesCodec.reasoningItem(id: item.itemKey, text: "", signature: nil, origin: OpenAIResponsesCodec.wire),
        ], into: &out)
    }

    private mutating func openSummaryPart(_ out: inout [ServerSentEvent]) {
        guard let item = reasoning, !item.hasPart else { return }
        reasoning?.hasPart = true
        emit("response.reasoning_summary_part.added", [
            "item_id": .string(item.itemKey),
            "output_index": .integer(item.outputIndex),
            "summary_index": .integer(0),
            "part": .fields(["type": .string("summary_text"), "text": .string("")]),
        ], into: &out)
    }

    private mutating func closeReasoning(_ out: inout [ServerSentEvent]) {
        guard let item = reasoning else { return }
        reasoning = nil
        if item.hasPart {
            emit("response.reasoning_summary_text.done", [
                "item_id": .string(item.itemKey),
                "output_index": .integer(item.outputIndex),
                "summary_index": .integer(0),
                "text": .string(item.text),
            ], into: &out)
            emit("response.reasoning_summary_part.done", [
                "item_id": .string(item.itemKey),
                "output_index": .integer(item.outputIndex),
                "summary_index": .integer(0),
                "part": .fields(["type": .string("summary_text"), "text": .string(item.text)]),
            ], into: &out)
        }
        let done = OpenAIResponsesCodec.reasoningItem(id: item.itemKey, text: item.text, signature: item.signature, origin: origin)
        close(item.outputIndex, done, into: &out)
    }

    private mutating func openTool(index: Int, callID: String, name: String, into out: inout [ServerSentEvent]) {
        closeText(&out)
        closeReasoning(&out)
        guard tools[index] == nil else { return }
        let custom = customTools.contains(name)
        let item = ToolItem(
            outputIndex: claimOutputIndex(),
            itemKey: GatewayIdentifiers.random(custom ? "ctc_" : "fc_"),
            callKey: callID,
            name: name,
            custom: custom
        )
        tools[index] = item
        toolOrder.append(index)
        emit("response.output_item.added", [
            "output_index": .integer(item.outputIndex),
            "item": toolItem(item, status: "in_progress", arguments: ""),
        ], into: &out)
    }

    private mutating func closeTool(_ index: Int, into out: inout [ServerSentEvent]) {
        guard let item = tools.removeValue(forKey: index) else { return }
        let arguments = item.custom || !item.arguments.isEmpty ? item.arguments : "{}"
        if item.custom {
            let input = GatewayTool.customInput(from: item.arguments)
            emit("response.custom_tool_call_input.delta", [
                "item_id": .string(item.itemKey),
                "output_index": .integer(item.outputIndex),
                "delta": .string(input),
            ], into: &out)
            emit("response.custom_tool_call_input.done", [
                "item_id": .string(item.itemKey),
                "output_index": .integer(item.outputIndex),
                "input": .string(input),
            ], into: &out)
        } else {
            emit("response.function_call_arguments.done", [
                "item_id": .string(item.itemKey),
                "output_index": .integer(item.outputIndex),
                "arguments": .string(arguments),
            ], into: &out)
        }
        close(item.outputIndex, toolItem(item, status: "completed", arguments: arguments), into: &out)
    }

    private func toolItem(_ item: ToolItem, status: String, arguments: String) -> GatewayJSON {
        OpenAIResponsesCodec.toolCallItem(
            id: item.itemKey,
            callID: item.callKey,
            name: item.name,
            arguments: arguments,
            custom: item.custom,
            status: status
        )
    }

    private mutating func close(_ outputIndex: Int, _ item: GatewayJSON, into out: inout [ServerSentEvent]) {
        closed[outputIndex] = item
        emit("response.output_item.done", ["output_index": .integer(outputIndex), "item": item], into: &out)
    }
}
