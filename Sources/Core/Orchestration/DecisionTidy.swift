import Foundation

public enum DecisionTidy {
    public static func withdrawOrphans(in store: Store, now: Date = Date()) async {
        let open = await DecisionBook.all(in: store).filter(\.isOpen)
        guard !open.isEmpty else { return }
        let live = Set(((try? await store.workspaces()) ?? []).map(\.id))
        var gone: Set<DecisionID> = []
        for decision in open {
            guard live.contains(decision.workspaceID) else {
                gone.insert(decision.id)
                continue
            }
            let chat = try? await store.session(id: decision.sessionID)
            if chat == nil || chat?.archivedAt != nil { gone.insert(decision.id) }
        }
        guard !gone.isEmpty else { return }
        let ids = gone
        try? await DecisionBook.withdrawAll(where: { ids.contains($0.id) }, in: store, now: now)
    }
}
