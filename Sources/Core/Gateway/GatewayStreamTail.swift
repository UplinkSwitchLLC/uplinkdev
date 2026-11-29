import Foundation

public struct GatewayStreamTail: Sendable {
    public let wire: GatewayWireProtocol
    private var sawStopReason = false
    private var sawEnd = false
    private var openBlocks: [Int] = []
    private var lastSequence: Int?
    private var chunkKey: String?
    private var model: String?

    public init(wire: GatewayWireProtocol) {
        self.wire = wire
    }

    public mutating func observe(_ event: ServerSentEvent) {
        let data = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if wire == .openAIChat, data == "[DONE]" {
            sawEnd = true
            return
        }
        guard let json = GatewayJSON.parse(data), json.members != nil else { return }
        switch wire {
        case .openAIChat:
            chunkKey = chunkKey ?? json["id"]?.string
            model = model ?? json["model"]?.string
            if json["choices"]?.items?.contains(where: { $0["finish_reason"]?.string != nil }) == true { sawStopReason = true }
        case .anthropicMessages:
            switch json["type"]?.string ?? event.event {
            case "content_block_start":
                if let index = json["index"]?.int, !openBlocks.contains(index) { openBlocks.append(index) }
            case "content_block_stop":
                if let index = json["index"]?.int { openBlocks.removeAll { $0 == index } }
            case "message_delta":
                if json["delta"]?["stop_reason"]?.string != nil { sawStopReason = true }
            case "message_stop":
                sawEnd = true
            default:
                break
            }
        case .openAIResponses:
            if let sequence = json["sequence_number"]?.int { lastSequence = sequence }
            if ["response.completed", "response.incomplete", "response.failed"].contains(json["type"]?.string ?? event.event ?? "") {
                sawEnd = true
            }
        case .gemini:
            break
        }
    }

    public var isComplete: Bool {
        switch wire {
        case .openAIChat, .anthropicMessages: sawStopReason && sawEnd
        case .openAIResponses: sawEnd
        case .gemini: true
        }
    }

    public func closing(
        _ answer: GatewayCanonicalResponse, request: GatewayCanonicalRequest
    ) -> (events: [ServerSentEvent], note: String?) {
        guard !isComplete else { return ([], nil) }
        let calls = answer.parts.contains(where: \.isToolCall)
        let stop: GatewayStopReason = answer.stop == .endTurn && calls ? .toolUse : answer.stop
        var events: [ServerSentEvent] = []
        var added: [String] = []
        switch wire {
        case .openAIChat:
            if !sawStopReason {
                let reason = OpenAIChatCodec.finishReason(stop)
                events.append(ServerSentEvent(data: GatewayJSON.fields([
                    "id": .string(chunkKey ?? answer.id),
                    "object": .string("chat.completion.chunk"),
                    "created": .integer(Int(Date().timeIntervalSince1970)),
                    "model": .string(model ?? answer.model),
                    "choices": .array([.fields([
                        "index": .integer(0), "delta": .object([]), "finish_reason": .string(reason),
                    ])]),
                ]).text))
                added.append("finish_reason \(reason)")
            }
            if !sawEnd {
                events.append(ServerSentEvent(data: "[DONE]"))
                added.append("[DONE]")
            }
        case .anthropicMessages:
            for index in openBlocks {
                events.append(Self.anthropic(.fields(["type": .string("content_block_stop"), "index": .integer(index)])))
            }
            if !sawStopReason {
                let reason = AnthropicMessagesCodec.wireStopReason(stop)
                events.append(Self.anthropic(.fields([
                    "type": .string("message_delta"),
                    "delta": .fields([
                        "stop_reason": .string(reason.reason),
                        "stop_sequence": reason.sequence.map(GatewayJSON.string) ?? .null,
                    ]),
                    "usage": .fields(["output_tokens": .integer(answer.usage.output)]),
                ])))
                added.append("stop_reason \(reason.reason)")
            }
            if !sawEnd {
                events.append(Self.anthropic(.fields(["type": .string("message_stop")])))
                added.append("message_stop")
            }
        case .openAIResponses:
            var response = answer
            response.stop = stop
            events.append(ServerSentEvent(event: "response.completed", data: GatewayJSON.fields([
                "type": .string("response.completed"),
                "sequence_number": .integer((lastSequence ?? -1) + 1),
                "response": OpenAIResponsesCodec.encodeResponse(response, request: request),
            ]).text))
            added.append("response.completed")
        case .gemini:
            break
        }
        guard !added.isEmpty else { return ([], nil) }
        return (events, "the stream ended without its finish marker; the gateway added " + added.joined(separator: " and "))
    }

    public static func separator(after relayed: Data) -> Data {
        let newline = UInt8(ascii: "\n")
        if relayed.isEmpty || relayed.suffix(2) == Data([newline, newline]) { return Data() }
        return relayed.last == newline ? Data([newline]) : Data([newline, newline])
    }

    private static func anthropic(_ json: GatewayJSON) -> ServerSentEvent {
        ServerSentEvent(event: json["type"]?.string, data: json.text)
    }
}
