import Foundation

public enum DecisionDesk {
    public static func answer(
        _ id: DecisionID,
        option: String?,
        text: String?,
        by answerer: DecisionAnswerer,
        from source: WorkspaceMessageEnd,
        store: Store,
        now: Date = Date(),
        deliver: WorkspaceMessageDelivering
    ) async -> Result<Decision, DecisionRefusal> {
        guard let found = await DecisionBook.decision(id, in: store) else { return .failure(.unknown(id.rawValue)) }
        let choice: DecisionChoice
        switch DecisionChoice.read(option: option, text: text, for: found) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let read): choice = read
        }
        let answer = DecisionAnswer(option: choice.option, text: choice.text, at: now, by: answerer)
        let message = WorkspaceMessageID.new()
        let claimed: Decision
        do {
            switch try await DecisionBook.claim(id, as: .answered(answer), message: message, in: store, now: now) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let decision): claimed = decision
            }
        } catch {
            return .failure(.unreadable(error.readableMessage))
        }
        let words = DecisionMessage.answered(claimed, answer: answer, source: source)
        return await send(claimed, words: words, id: message, from: source, store: store, reopening: true, deliver: deliver)
    }

    public static func expireDue(
        store: Store, now: Date = Date(), deliver: WorkspaceMessageDelivering
    ) async -> [Decision] {
        let due = await DecisionBook.all(in: store).filter { $0.isOpen && $0.hasExpired(at: now) }
        var expired: [Decision] = []
        for decision in due {
            let message = WorkspaceMessageID.new()
            guard case .success(let claimed)? = try? await DecisionBook.claim(
                decision.id, as: .expired(at: now), message: message, in: store, now: now
            ) else { continue }
            let words = DecisionMessage.expired(claimed, at: now)
            if case .success(let settled) = await send(
                claimed, words: words, id: message, from: .ownerClient, store: store, reopening: false, deliver: deliver
            ) {
                expired.append(settled)
            }
        }
        return expired
    }

    private static func send(
        _ decision: Decision,
        words: String,
        id message: WorkspaceMessageID,
        from source: WorkspaceMessageEnd,
        store: Store,
        reopening: Bool,
        deliver: WorkspaceMessageDelivering
    ) async -> Result<Decision, DecisionRefusal> {
        let workspace = try? await store.workspace(id: decision.workspaceID)
        var project: Repo?
        if let workspace { project = try? await store.repo(id: workspace.repoID) }
        let outgoing = WorkspaceMessage(
            id: message,
            source: source,
            target: WorkspaceMessageEnd(
                workspaceID: decision.workspaceID, workspace: workspace?.name ?? "", project: project?.name ?? ""
            ),
            replySessionID: decision.sessionID,
            text: words
        )
        let outcome: WorkspaceMessageDeliveryOutcome = workspace == nil
            ? .refused("The workspace that asked is no longer in UplinkDev.")
            : await deliver(outgoing)
        let delivered: Bool
        let reason: String
        switch outcome {
        case .sent:
            delivered = true
            reason = ""
        case .refused(let sentence):
            delivered = false
            reason = sentence
        }
        do {
            try await DecisionBook.settle(
                decision.id, message: message, delivered: delivered, reopening: reopening, in: store, now: Date()
            )
        } catch {
            return .failure(.unreadable(error.readableMessage))
        }
        guard delivered else { return .failure(.notDelivered(reason)) }
        return .success(await DecisionBook.decision(decision.id, in: store) ?? decision)
    }
}
