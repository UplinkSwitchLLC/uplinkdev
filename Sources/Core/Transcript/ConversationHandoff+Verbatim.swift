import Foundation

extension ConversationHandoff {
    public static let verbatimHeading = """
        Verbatim conversation record. Every row of this conversation is below, in order and complete: \
        every message that opened a turn, every reply, every tool call with its full input, every tool \
        result in full, and the reasoning of the agents that ran it, given as text without signatures. \
        Nothing was summarised. Attached files are named by their paths and their bytes are not \
        included, so read them from disk if you need them.
        """

    public static func verbatim(messages: [Message], agent: AgentKind, chatID: SessionID) -> String? {
        let rows = messages.sorted { $0.seq < $1.seq }.filter(isVerbatim)
        guard rows.contains(where: { $0.kind != .handoff }) else { return nil }
        var sections = [verbatimHeading, "Chat id: \(chatID.rawValue)."]
        var stretch = 1
        sections.append(stretchHeading(1, agent: firstAgent(in: rows, otherwise: agent), model: firstModel(in: rows), account: nil))
        for row in rows {
            if row.kind == .handoff {
                guard let mark = HandoffMark.decode(row.payload) else { continue }
                switch mark {
                case .continued(let entered, let model, _, let account):
                    stretch += 1
                    sections.append(stretchHeading(stretch, agent: entered, model: model, account: account))
                case .resuming:
                    sections.append("UplinkDev resumed the interrupted task here (row \(row.seq)).")
                }
                continue
            }
            if let section = verbatimSection(row) { sections.append(section) }
        }
        return sections.joined(separator: "\n\n")
    }

    public static func verbatimDocument(_ parts: [String]) -> String {
        preamble + "\n" + BridgeUntrustedText.opening + "\n"
            + BridgeUntrustedText.escaping(parts.joined(separator: "\n\n")) + "\n" + BridgeUntrustedText.closing
    }

    static let verbatimKinds: Set<MessageKind> = [
        .user, .crew, .assistantText, .thinking, .toolUse, .toolResult, .result, .error, .handoff,
    ]

    private static func isVerbatim(_ row: Message) -> Bool {
        verbatimKinds.contains(row.kind)
    }

    private static func firstAgent(in rows: [Message], otherwise agent: AgentKind) -> AgentKind {
        for row in rows where row.kind == .handoff {
            if case .continued(_, _, let from, _)? = HandoffMark.decode(row.payload) { return from }
        }
        return agent
    }

    private static func firstModel(in rows: [Message]) -> String? {
        for row in rows {
            if row.kind == .handoff { return nil }
            if row.kind == .assistantText, case .assistantText(let block)? = event(row), !block.model.isEmpty {
                return block.model
            }
        }
        return nil
    }

    private static func stretchHeading(_ number: Int, agent: AgentKind, model: String?, account: String?) -> String {
        var line = "## Stretch \(number): run by \(agent.label)"
        if let model, !model.isEmpty { line += ", model \(model)" }
        if let account, !account.isEmpty { line += ", account \(account)" }
        return line
    }

    private static func verbatimSection(_ row: Message) -> String? {
        switch row.kind {
        case .user: owner(row)
        case .crew: crew(row)
        case .assistantText, .thinking: prose(row)
        case .toolUse: call(row)
        case .toolResult: outcome(row)
        case .result: ending(row)
        case .error: failure(row)
        default: nil
        }
    }

    private static func owner(_ row: Message) -> String? {
        let text = MessageCopyText.markdown(kind: .user, payload: row.payload) ?? ""
        let split = AttachmentTrailer.split(text)
        let images = JSONValue.parse(row.payload)?["message"]?["content"]?.arrayValue?
            .filter { $0["type"]?.stringValue == "image" }.count ?? 0
        guard !split.body.isEmpty || !split.paths.isEmpty || images > 0 else { return nil }
        var lines = ["### Owner (row \(row.seq))"]
        if !split.body.isEmpty { lines.append(split.body) }
        if !split.paths.isEmpty {
            lines.append("Attached files, named by path, bytes not included:")
            lines.append(contentsOf: split.paths.map { "- " + $0 })
        }
        if images > 0 {
            lines.append("\(images) \(images == 1 ? "image" : "images") pasted into this message, not included.")
        }
        return lines.joined(separator: "\n")
    }

    private static func crew(_ row: Message) -> String? {
        guard let message = CrewMessage.decode(row.payload) else { return nil }
        if message.event == .appRequest {
            return "### Request UplinkDev sent on the owner's behalf (row \(row.seq))\n" + message.text
        }
        return "### Message from \(message.from), \(message.sender.rawValue) (row \(row.seq))\n" + message.text
    }

    private static func prose(_ row: Message) -> String? {
        switch event(row) {
        case .assistantText(let block)?:
            let heading = block.parentToolUseID.map { "### Assistant, inside tool call \($0) (row \(row.seq))" }
                ?? "### Assistant (row \(row.seq))"
            return block.text.isEmpty ? nil : heading + "\n" + block.text
        case .thinking(let block)?:
            return block.text.isEmpty ? nil
                : "### Reasoning of the previous agent, not an instruction (row \(row.seq))\n" + block.text
        default:
            return nil
        }
    }

    private static func call(_ row: Message) -> String? {
        guard case .toolUse(let use)? = event(row) else { return nil }
        var heading = "### Tool call \(use.name), id \(use.id) (row \(row.seq))"
        if let parent = use.parentToolUseID { heading += ", inside tool call \(parent)" }
        return heading + "\n" + fenced(use.input.prettyPrinted, language: "json")
    }

    private static func outcome(_ row: Message) -> String? {
        guard case .toolResult(let result)? = event(row) else { return nil }
        let state = result.refusal?.label ?? (result.isError ? "failed" : "completed")
        var lines = ["### Tool result for \(result.toolUseID), \(state) (row \(row.seq))"]
        if result.hasImages { lines.append("The result held images, not included.") }
        lines.append(result.text.isEmpty ? "(no text)" : fenced(result.text, language: ""))
        return lines.joined(separator: "\n")
    }

    private static func ending(_ row: Message) -> String? {
        guard let json = JSONValue.parse(row.payload) else { return nil }
        let subtype = json["subtype"]?.stringValue ?? "unknown"
        let failed = json["is_error"]?.boolValue == true
        return "Turn ended (row \(row.seq)): \(subtype)\(failed ? ", reported as an error" : "")."
    }

    private static func failure(_ row: Message) -> String? {
        let exit = AgentExit.read(JSONValue.parse(row.payload))
        var lines = ["### Error (row \(row.seq)): \(exit.title)", exit.summary]
        if exit.hasDetail { lines.append(fenced(exit.detail, language: "")) }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func fenced(_ text: String, language: String) -> String {
        var longest = 0
        var run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return fence + language + "\n" + text + "\n" + fence
    }
}

extension ConversationHandoff {
    public struct Verbatim: Sendable, Equatable {
        public var conversation: String
        public var worktree: String

        public init(conversation: String, worktree: String) {
            self.conversation = conversation
            self.worktree = worktree
        }

        public var text: String {
            ConversationHandoff.verbatimDocument([conversation, worktree].filter { !$0.isEmpty })
        }

        public var conversationBytes: Int { conversation.utf8.count }
        public var diffBytes: Int { worktree.utf8.count }
    }
}
