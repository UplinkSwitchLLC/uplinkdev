import Foundation

struct OpenAIChatStreamDecoder: GatewayStreamDecoder {
    private var started = false
    private var slots: [Int: Int] = [:]
    private var seenCalls: [String] = []
    private var lastWireIndex: Int?

    mutating func decode(_ event: ServerSentEvent) -> [GatewayStreamEvent] {
        let data = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard data != "[DONE]", let chunk = GatewayJSON.parse(data), chunk.members != nil else { return [] }
        if let error = chunk["error"], !error.isNull {
            let code = error["code"]?.int ?? 0
            return [.failure(
                status: (400 ... 599).contains(code) ? code : 500,
                kind: error["type"]?.string ?? error["code"]?.string ?? "server_error",
                message: error["message"]?.string ?? error.string ?? error.text
            )]
        }
        guard event.event != "ping", Self.carriesAnswer(chunk) else { return [] }
        var out: [GatewayStreamEvent] = []
        if !started {
            started = true
            out.append(.start(id: chunk["id"]?.string ?? GatewayIdentifiers.random("chatcmpl-"), model: chunk["model"]?.string ?? ""))
        }
        let choices = chunk["choices"]?.items ?? []
        if let choice = choices.first(where: { ($0["index"]?.int ?? 0) == 0 }) {
            let delta = choice["delta"]
            if let reasoning = OpenAIChatCodec.reasoningText(delta) { out.append(.thinkingDelta(reasoning)) }
            if let signature = delta?["reasoning_signature"]?.string, !signature.isEmpty { out.append(.thinkingSignature(signature)) }
            if let text = delta?["content"]?.string, !text.isEmpty { out.append(.textDelta(text)) }
            if let refusal = delta?["refusal"]?.string, !refusal.isEmpty { out.append(.textDelta(refusal)) }
            for call in delta?["tool_calls"]?.items ?? [] { out += toolCall(call) }
            if let reason = choice["finish_reason"]?.string { out.append(.finish(OpenAIChatCodec.stopReason(reason))) }
        }
        if let usage = chunk["usage"], usage.members != nil { out.append(.usage(OpenAIChatCodec.decodeUsage(usage))) }
        return out
    }

    mutating func finish() -> [GatewayStreamEvent] { [] }

    static func carriesAnswer(_ chunk: GatewayJSON) -> Bool {
        guard chunk["type"]?.string != "ping" else { return false }
        return !(chunk["choices"]?.items ?? []).isEmpty || chunk["usage"]?.members != nil
    }

    private mutating func toolCall(_ call: GatewayJSON) -> [GatewayStreamEvent] {
        let id = call["id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let wireIndex = call["index"]?.int ?? id.map { seenCalls.firstIndex(of: $0) ?? seenCalls.count } ?? lastWireIndex ?? 0
        if let id, !seenCalls.contains(id) { seenCalls.append(id) }
        lastWireIndex = wireIndex
        var out: [GatewayStreamEvent] = []
        let index: Int
        if let known = slots[wireIndex] {
            index = known
        } else {
            index = slots.count
            slots[wireIndex] = index
            let name = call["function"]?["name"]?.string ?? ""
            out.append(.toolCallStart(index: index, id: id ?? GatewayIdentifiers.random("call_"), name: name))
        }
        if let arguments = call["function"]?["arguments"]?.string, !arguments.isEmpty {
            out.append(.toolCallDelta(index: index, arguments: arguments))
        }
        return out
    }
}

struct OpenAIChatStreamEncoder: GatewayStreamEncoder {
    private let origin: GatewayWireProtocol
    private let created = Int(Date().timeIntervalSince1970)
    private var completion: String
    private var model: String
    private var started = false
    private var signature = ""
    private var stop: GatewayStopReason = .endTurn
    private var usage = GatewayUsage()
    private var failed = false
    private var closed = false

    init(request: GatewayCanonicalRequest, origin: GatewayWireProtocol = .openAIChat) {
        self.origin = origin
        completion = GatewayIdentifiers.random("chatcmpl-")
        model = request.model
    }

    mutating func encode(_ event: GatewayStreamEvent) -> [ServerSentEvent] {
        guard !failed, !closed else { return [] }
        if case .start(let id, let model) = event {
            if !id.isEmpty { completion = id }
            if !model.isEmpty { self.model = model }
        }
        var out = opening()
        if case .thinkingSignature(let piece) = event {
            signature += piece
            return out
        }
        out += flushSignature()
        switch event {
        case .start, .thinkingSignature, .redactedThinking:
            break
        case .textDelta(let text):
            out.append(chunk(delta: .fields(["content": .string(text)])))
        case .thinkingDelta(let text):
            out.append(chunk(delta: .fields(["reasoning_content": .string(text)])))
        case .toolCallStart(let index, let id, let name):
            out.append(chunk(delta: .fields(["tool_calls": .array([.fields([
                "index": .integer(index),
                "id": .string(id),
                "type": .string("function"),
                "function": .fields(["name": .string(name), "arguments": .string("")]),
            ])])])))
        case .toolCallDelta(let index, let arguments):
            out.append(chunk(delta: .fields(["tool_calls": .array([.fields([
                "index": .integer(index),
                "function": .fields(["arguments": .string(arguments)]),
            ])])])))
        case .usage(let later):
            usage = usage.merging(later)
        case .finish(let reason):
            stop = reason
        case .failure(let status, let kind, let message):
            failed = true
            out.append(ServerSentEvent(data: OpenAIChatCodec.errorObject(status: status, kind: kind, message: message).text))
        }
        return out
    }

    mutating func finish() -> [ServerSentEvent] {
        guard !closed else { return [] }
        closed = true
        guard !failed else { return [ServerSentEvent(data: "[DONE]")] }
        var out = opening() + flushSignature()
        out.append(chunk(delta: .object([]), finishReason: .string(OpenAIChatCodec.finishReason(stop))))
        out.append(ServerSentEvent(data: envelope(choices: [], usage: OpenAIChatCodec.encodeUsage(usage)).text))
        out.append(ServerSentEvent(data: "[DONE]"))
        return out
    }

    private mutating func opening() -> [ServerSentEvent] {
        guard !started else { return [] }
        started = true
        return [chunk(delta: .fields(["role": .string("assistant"), "content": .string("")]))]
    }

    private mutating func flushSignature() -> [ServerSentEvent] {
        guard !signature.isEmpty else { return [] }
        let wrapped = GatewaySignature.wrap(signature, origin: origin, for: OpenAIChatCodec.wire)
        signature = ""
        return [chunk(delta: .fields(["reasoning_signature": .string(wrapped)]))]
    }

    private func chunk(delta: GatewayJSON, finishReason: GatewayJSON = .null) -> ServerSentEvent {
        let choice = GatewayJSON.fields(["index": .integer(0), "delta": delta, "finish_reason": finishReason])
        return ServerSentEvent(data: envelope(choices: [choice], usage: nil).text)
    }

    private func envelope(choices: [GatewayJSON], usage: GatewayJSON?) -> GatewayJSON {
        .fields([
            "id": .string(completion),
            "object": .string("chat.completion.chunk"),
            "created": .integer(created),
            "model": .string(model),
            "choices": .array(choices),
            "usage": usage,
        ])
    }
}
