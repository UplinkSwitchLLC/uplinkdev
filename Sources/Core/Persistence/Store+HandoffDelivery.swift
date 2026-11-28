import Foundation

extension Store {
    public func recordHandoffDelivery(_ form: HandoffDelivery.Form?, sessionID: SessionID) throws {
        guard let form else {
            try setSetting(HandoffDelivery.key(sessionID: sessionID), nil)
            return
        }
        guard let active = try activeSegment(sessionID: sessionID) else {
            throw SQLiteError(message: "chat has no active segment", sql: nil)
        }
        let record = HandoffDelivery(form: form, segment: active.id, cursor: active.cursorSeq)
        try setSetting(HandoffDelivery.key(sessionID: sessionID), record.encoded)
    }

    public func owedHandoffDelivery(sessionID: SessionID) throws -> HandoffDelivery? {
        guard let record = HandoffDelivery.decode(try setting(HandoffDelivery.key(sessionID: sessionID))),
              let active = try activeSegment(sessionID: sessionID), record.isOwed(by: active) else { return nil }
        return record
    }

    @concurrent public nonisolated func verbatimHandoff(
        sessionID: SessionID, afterSeq: Int = -1, excludingSeq: Int? = nil, workspacePath: String?
    ) async throws -> ConversationHandoff.Verbatim? {
        guard let session = try await session(id: sessionID) else { return nil }
        let rows = try await messages(sessionID: sessionID, afterSeq: afterSeq).filter { $0.seq != excludingSeq }
        var parts: [String] = []
        if let pending = try await pendingSourceRead(sessionID: sessionID),
           let origin = try await self.session(id: pending.id) {
            let source = try await messages(sessionID: pending.id).filter { $0.seq <= pending.throughSeq }
            if let told = ConversationHandoff.verbatim(messages: source, agent: origin.agentKind, chatID: pending.id) {
                parts.append("# The conversation this chat was opened from\n\n" + told)
            }
        }
        if let own = ConversationHandoff.verbatim(messages: rows, agent: session.agentKind, chatID: sessionID) {
            parts.append(parts.isEmpty ? own : "# This chat\n\n" + own)
        }
        guard !parts.isEmpty else { return nil }
        var worktree = ""
        if let workspacePath, let workspaceID = session.workspaceID, let workspace = try await workspace(id: workspaceID) {
            worktree = await HandoffWorktree.readVerbatim(path: workspacePath, base: workspace.baseBranch)?.text ?? ""
        }
        return ConversationHandoff.Verbatim(conversation: parts.joined(separator: "\n\n"), worktree: worktree)
    }

    func owedHandoffPrompt(
        _ text: String, session: Session, deliveredSeq: Int?, workspacePath: String, contextWindow: Int?
    ) async throws -> String? {
        guard let record = try owedHandoffDelivery(sessionID: session.id) else { return nil }
        switch record.form {
        case .file(let relative):
            let digest = try await handoffDigest(
                text, session: session, deliveredSeq: deliveredSeq, workspacePath: workspacePath, contextWindow: contextWindow
            )
            return HandoffFile.pointer(to: relative) + "\n\n" + digest
        case .verbatim:
            guard let verbatim = try await verbatimHandoff(
                sessionID: session.id, afterSeq: record.cursor, excludingSeq: deliveredSeq, workspacePath: workspacePath
            ) else { return nil }
            return verbatim.text + "\n\n" + text
        }
    }
}
