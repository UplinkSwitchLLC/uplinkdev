import Foundation

extension HandoffPlan {
    public static func request(
        store: Store, sessionID: SessionID, workspacePath: String?,
        target: AgentKind, model: String, mode: HandoffMode, contextWindow: Int?
    ) async throws -> HandoffRequest {
        let verbatim = try await store.verbatimHandoff(sessionID: sessionID, workspacePath: workspacePath)
        return HandoffRequest(
            target: target, model: model, mode: mode,
            conversationBytes: verbatim?.conversationBytes ?? 0, diffBytes: verbatim?.diffBytes ?? 0,
            contextWindow: contextWindow
        )
    }

    public static func delivery(
        _ mode: HandoffMode, store: Store, sessionID: SessionID, workspacePath: String?, at date: Date
    ) async throws -> HandoffDelivery.Form? {
        switch mode {
        case .digest:
            return nil
        case .verbatim:
            return .verbatim
        case .verbatimFile:
            guard let workspacePath else { throw HandoffFileError.noWorktree }
            let verbatim = try await store.verbatimHandoff(sessionID: sessionID, workspacePath: workspacePath)
            guard let verbatim else { return nil }
            return .file(try HandoffFile.write(verbatim.text, in: workspacePath, at: date))
        }
    }
}
