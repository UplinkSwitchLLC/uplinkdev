import Foundation

extension NativeConversation {
    public static func rebuild(from rows: [Message], conversationKey: String) -> NativeConversation {
        var conversation = NativeConversation()
        var lastAssistant: String?
        for row in rows {
            guard let json = JSONValue.parse(row.payload), json["session_id"]?.stringValue == conversationKey else { continue }
            switch json["type"]?.stringValue {
            case "system":
                lastAssistant = nil
                switch json["subtype"]?.stringValue {
                case NativeTranscript.promptSubtype:
                    conversation.appendUser(json["text"]?.stringValue ?? "")
                case NativeTranscript.compactionSubtype:
                    conversation.replace(withSummary: json["summary"]?.stringValue ?? "")
                default:
                    break
                }
            case "assistant":
                guard let message = json["message"], let block = message["content"]?[0],
                      let part = assistantPart(block) else { continue }
                let key = message["id"]?.stringValue ?? ""
                if lastAssistant == key, conversation.messages.last?.role == .assistant {
                    conversation.extendLastAssistant(with: part)
                } else {
                    conversation.appendAssistant([part])
                }
                lastAssistant = key
            case "user":
                lastAssistant = nil
                guard let block = json["message"]?["content"]?[0], block["type"]?.stringValue == "tool_result",
                      let key = block["tool_use_id"]?.stringValue else { continue }
                let text = AgentEvent.renderToolResultContent(block["content"]).text
                conversation.appendResult(key, NativeToolOutcome(text: text, isError: block["is_error"]?.boolValue ?? false))
            default:
                continue
            }
        }
        return conversation
    }

    static func assistantPart(_ block: JSONValue) -> GatewayPart? {
        switch block["type"]?.stringValue {
        case "text":
            return block["text"]?.stringValue.map { .text($0) }
        case "thinking":
            let signature = block["signature"]?.stringValue
            return .thinking(
                text: block["thinking"]?.stringValue ?? "",
                signature: signature?.isEmpty == false ? signature : nil,
                origin: .anthropicMessages
            )
        case "redacted_thinking":
            return block["data"]?.stringValue.map { .redactedThinking(data: $0, origin: .anthropicMessages) }
        case "tool_use":
            guard let key = block["id"]?.stringValue else { return nil }
            let input = block["input"] ?? .object([:])
            let carried = input[NativeTranscript.callKey]
            return .toolCall(
                id: key,
                name: carried?["name"]?.stringValue ?? block["name"]?.stringValue ?? "",
                arguments: carried?["arguments"]?.stringValue ?? input.compactJSON
            )
        default:
            return nil
        }
    }

    mutating func extendLastAssistant(with part: GatewayPart) {
        guard let last = messages.indices.last, messages[last].role == .assistant else { return }
        messages[last].parts.append(part)
    }

    mutating func appendResult(_ key: String, _ outcome: NativeToolOutcome) {
        let part = GatewayPart.toolResult(id: key, content: [.text(outcome.text)], isError: outcome.isError)
        if let last = messages.indices.last, messages[last].role == .user,
           messages[last].parts.allSatisfy(\.isToolResult) {
            messages[last].parts.append(part)
        } else {
            messages.append(GatewayMessage(role: .user, parts: [part]))
        }
    }
}
