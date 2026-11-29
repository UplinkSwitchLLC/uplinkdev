import Foundation

public enum DecisionBook {
    public static let key = "decisions"

    struct Refused: Error {
        let refusal: DecisionRefusal
    }

    static func decode(_ raw: String?) -> [Decision] {
        QueueStore.decode([Decision].self, raw) ?? []
    }

    static func encode(_ decisions: [Decision]) throws -> String? {
        decisions.isEmpty ? nil : try QueueStore.encode(decisions)
    }

    public static func all(in store: Store) async -> [Decision] {
        decode(try? await store.setting(key))
    }

    public static func decision(_ id: DecisionID, in store: Store) async -> Decision? {
        await all(in: store).first { $0.id == id }
    }

    public static func find(_ given: String, among decisions: [Decision]) -> Decision? {
        let text = given.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if let exact = decisions.first(where: { $0.id.rawValue == text }) { return exact }
        guard text.count >= 6 else { return nil }
        let matches = decisions.filter { $0.id.rawValue.hasPrefix(text) }
        return matches.count == 1 ? matches[0] : nil
    }

    public static func holdsChat(_ sessionID: SessionID, in store: Store) async -> Decision? {
        await all(in: store).first { $0.sessionID == sessionID && $0.holdsChat }
    }

    static func pruned(_ decisions: [Decision], now: Date) -> [Decision] {
        let kept = decisions.filter { decision in
            guard let closed = decision.state.closedAt, !decision.isDelivering else { return true }
            return now.timeIntervalSince(closed) < Decision.keptClosed
        }
        let closed = kept.filter { !$0.isOpen && !$0.isDelivering }
        guard closed.count > Decision.keptClosedCount else { return kept }
        let dropped = Set(closed.sorted { $0.createdAt > $1.createdAt }.dropFirst(Decision.keptClosedCount).map(\.id))
        return kept.filter { !dropped.contains($0.id) }
    }

    public static func add(_ decision: Decision, in store: Store) async throws -> Result<Decision, DecisionRefusal> {
        do {
            _ = try await store.updateSetting(key) { raw in
                var current = pruned(decode(raw), now: decision.createdAt)
                let open = current.filter { $0.isOpen(at: decision.createdAt) }
                guard open.count(where: { $0.sessionID == decision.sessionID }) < Decision.openPerChat else {
                    throw Refused(refusal: .chatFull)
                }
                guard open.count(where: { $0.workspaceID == decision.workspaceID }) < Decision.openPerWorkspace else {
                    throw Refused(refusal: .workspaceFull)
                }
                current.append(decision)
                return try encode(current)
            }
        } catch let refused as Refused {
            return .failure(refused.refusal)
        }
        return .success(decision)
    }

    @discardableResult
    static func change(
        _ id: DecisionID, in store: Store, now: Date, _ edit: @Sendable (inout Decision) throws -> Void
    ) async throws -> Result<Decision, DecisionRefusal> {
        let written: String?
        do {
            written = try await store.updateSetting(key) { raw in
                var current = pruned(decode(raw), now: now)
                guard let index = current.firstIndex(where: { $0.id == id }) else {
                    throw Refused(refusal: .unknown(id.rawValue))
                }
                try edit(&current[index])
                return try encode(current)
            }
        } catch let refused as Refused {
            return .failure(refused.refusal)
        }
        guard let changed = decode(written).first(where: { $0.id == id }) else { return .failure(.unknown(id.rawValue)) }
        return .success(changed)
    }

    public static func withdraw(_ id: DecisionID, in store: Store, now: Date = Date()) async throws -> Result<Decision, DecisionRefusal> {
        try await change(id, in: store, now: now) { decision in
            guard decision.isOpen else { throw Refused(refusal: .notOpen(id.rawValue, state: decision.state.word)) }
            decision.state = .withdrawn(at: now)
        }
    }

    public static func withdrawAll(where shouldGo: @Sendable (Decision) -> Bool, in store: Store, now: Date = Date()) async throws {
        _ = try await store.updateSetting(key) { raw in
            var current = decode(raw)
            let going = current.indices.filter { current[$0].isOpen && shouldGo(current[$0]) }
            guard !going.isEmpty else { return raw }
            for index in going { current[index].state = .withdrawn(at: now) }
            return try encode(pruned(current, now: now))
        }
    }

    static func claim(
        _ id: DecisionID, as state: DecisionState, message: WorkspaceMessageID, in store: Store, now: Date
    ) async throws -> Result<Decision, DecisionRefusal> {
        try await change(id, in: store, now: now) { decision in
            guard decision.isOpen else { throw Refused(refusal: .notOpen(id.rawValue, state: decision.state.word)) }
            if case .answered = state, decision.hasExpired(at: now) { throw Refused(refusal: .expired(id.rawValue)) }
            decision.state = state
            decision.delivery = DecisionDelivery(message: message, claimedAt: now)
        }
    }

    static func settle(
        _ id: DecisionID, message: WorkspaceMessageID, delivered: Bool, reopening: Bool = true, in store: Store, now: Date
    ) async throws {
        try await change(id, in: store, now: now) { decision in
            guard decision.delivery?.message == message else { return }
            if delivered {
                decision.delivery?.deliveredAt = now
            } else {
                if reopening { decision.state = .open }
                decision.delivery = nil
            }
        }
    }

    public static func recover(claimedBefore launch: Date, in store: Store, now: Date = Date()) async throws {
        let stuck = await all(in: store).filter { decision in
            guard let delivery = decision.delivery, delivery.deliveredAt == nil else { return false }
            return delivery.claimedAt < launch
        }
        for decision in stuck {
            guard let message = decision.delivery?.message else { continue }
            let arrived = (try? await store.workspaceMessage(id: message)) != nil
            try await settle(decision.id, message: message, delivered: arrived, in: store, now: now)
        }
    }
}
