import Foundation

public struct NativeConversation: Sendable, Hashable {
    public static let ephemeral = GatewayJSON.fields(["type": .string("ephemeral")])

    public static let compactCommand = "/compact"

    public static let compactInstruction = """
        Summarise this conversation so far so that it can replace the history and the work can go on from the summary alone. \
        Keep what the owner asked for, the decisions made, the files read and changed with what changed in each, \
        what is still to do, and anything that failed. Write it as plain prose and lists, with no tool calls.
        """

    public static let summaryLead = "This is a summary of the conversation so far, written when the owner asked for it to be compacted:\n\n"

    public internal(set) var messages: [GatewayMessage]

    public init(messages: [GatewayMessage] = []) {
        self.messages = messages
    }

    public var isEmpty: Bool { messages.isEmpty }

    public static func isCompaction(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines) == compactCommand
    }

    public mutating func appendUser(_ text: String) {
        messages.append(GatewayMessage(role: .user, parts: [.text(text)]))
    }

    public mutating func appendAssistant(_ parts: [GatewayPart]) {
        guard !parts.isEmpty else { return }
        messages.append(GatewayMessage(role: .assistant, parts: parts))
    }

    public mutating func appendResults(_ results: [(callKey: String, outcome: NativeToolOutcome)]) {
        guard !results.isEmpty else { return }
        messages.append(GatewayMessage(role: .user, parts: results.map { result in
            .toolResult(id: result.callKey, content: [.text(result.outcome.text)], isError: result.outcome.isError)
        }))
    }

    public mutating func replace(withSummary summary: String) {
        messages = [GatewayMessage(role: .user, parts: [.text(Self.summaryLead + summary)])]
    }

    public var closed: [GatewayMessage] {
        var out = messages
        var index = 0
        while index < out.count {
            defer { index += 1 }
            guard out[index].role == .assistant else { continue }
            let calls = out[index].parts.compactMap { part -> String? in
                if case .toolCall(let key, _, _, _, _) = part { return key }
                return nil
            }
            guard !calls.isEmpty else { continue }
            let followsWithUser = index + 1 < out.count && out[index + 1].role == .user
            let answered = Set((followsWithUser ? out[index + 1].parts : []).compactMap { part -> String? in
                if case .toolResult(let key, _, _, _, _) = part { return key }
                return nil
            })
            let synthetic = calls.filter { !answered.contains($0) }.map { key in
                GatewayPart.toolResult(id: key, content: [.text(NativeToolOutcome.cancelledText)], isError: true)
            }
            guard !synthetic.isEmpty else { continue }
            if followsWithUser {
                let results = out[index + 1].parts.prefix(while: \.isToolResult).count
                out[index + 1].parts.insert(contentsOf: synthetic, at: results)
            } else {
                out.insert(GatewayMessage(role: .user, parts: synthetic), at: index + 1)
            }
        }
        return out
    }

    public func request(
        model: String, system: String, tools: [GatewayTool], reasoning: GatewayReasoning?
    ) -> GatewayCanonicalRequest {
        var cachedTools = tools
        if !cachedTools.isEmpty { cachedTools[cachedTools.count - 1].cache = Self.ephemeral }
        var sent = closed
        if let last = sent.lastIndex(where: { $0.role == .user }), let part = sent[last].parts.last {
            sent[last].parts[sent[last].parts.count - 1] = Self.cached(part)
        }
        return GatewayCanonicalRequest(
            model: model,
            system: [.text(system, cache: Self.ephemeral)],
            messages: sent,
            tools: cachedTools,
            reasoning: reasoning,
            stream: true
        )
    }

    private static func cached(_ part: GatewayPart) -> GatewayPart {
        switch part {
        case .text(let text, _): .text(text, cache: ephemeral)
        case .image(let source, _): .image(source, cache: ephemeral)
        case .toolResult(let key, let content, let isError, let kind, _):
            .toolResult(id: key, content: content, isError: isError, kind: kind, cache: ephemeral)
        case .toolCall, .thinking, .redactedThinking, .opaque: part
        }
    }
}
