import Foundation

public enum WorkspaceReferenceBook {
    public static let key = "workspace.references"

    private struct Refusal: Error {
        let addition: WorkspaceReferenceAddition?
        let removal: WorkspaceReferenceRemoval?
    }

    static func decode(_ raw: String?) -> [String: [WorkspaceReference]] {
        QueueStore.decode([String: [WorkspaceReference]].self, raw) ?? [:]
    }

    public static func all(in store: Store) async -> [WorkspaceID: [WorkspaceReference]] {
        let stored = decode(try? await store.setting(key))
        guard !stored.isEmpty else { return [:] }
        guard let rows = try? await store.workspaces(includeArchived: true) else { return [:] }
        let known = Set(rows.map(\.id.rawValue))
        let strangers = Set(stored.keys).subtracting(known)
        if !strangers.isEmpty {
            _ = try? await store.updateSetting(key) { raw in
                var current = decode(raw)
                for id in strangers { current[id] = nil }
                return current.isEmpty ? nil : try QueueStore.encode(current)
            }
        }
        var answer: [WorkspaceID: [WorkspaceReference]] = [:]
        for (id, list) in stored where known.contains(id) && !list.isEmpty {
            answer[WorkspaceID(id)] = list
        }
        return answer
    }

    public static func stored(for id: WorkspaceID, in store: Store) async -> [WorkspaceReference] {
        decode(try? await store.setting(key))[id.rawValue] ?? []
    }

    public static func references(
        for workspace: Workspace, stored: [WorkspaceReference], jiraSite: String?
    ) -> [WorkspaceReference] {
        let inferred = WorkspaceReferenceInference.references(for: workspace, jiraSite: jiraSite)
            .filter { found in !stored.contains { $0.isSame(as: found) } }
        return stored.map { $0.resolved(jiraSite: jiraSite) } + inferred
    }

    public static func references(for workspace: Workspace, in store: Store) async -> [WorkspaceReference] {
        references(
            for: workspace,
            stored: await stored(for: workspace.id, in: store),
            jiraSite: await WorkspaceReferenceSite.load(from: store)
        )
    }

    public static func add(
        _ reference: WorkspaceReference,
        to id: WorkspaceID,
        by author: WorkspaceReferenceAuthor,
        at date: Date = Date(),
        in store: Store
    ) async throws -> WorkspaceReferenceAddition {
        let stamped = reference.by(author, at: date)
        do {
            _ = try await store.updateSetting(key) { raw in
                var current = decode(raw)
                var list = current[id.rawValue] ?? []
                if let existing = list.first(where: { $0.isSame(as: stamped) }) {
                    throw Refusal(addition: .alreadyThere(existing), removal: nil)
                }
                guard list.count < WorkspaceReference.maximumPerWorkspace else {
                    throw Refusal(addition: .full, removal: nil)
                }
                list.append(stamped)
                current[id.rawValue] = list
                return try QueueStore.encode(current)
            }
        } catch let refusal as Refusal {
            if let addition = refusal.addition { return addition }
            throw refusal
        }
        return .added(stamped)
    }

    public static func remove(
        _ reference: WorkspaceReference,
        from workspace: Workspace,
        in store: Store
    ) async throws -> WorkspaceReferenceRemoval {
        let before = await stored(for: workspace.id, in: store).first { $0.isSame(as: reference) }
        do {
            _ = try await store.updateSetting(key) { raw in
                var current = decode(raw)
                var list = current[workspace.id.rawValue] ?? []
                guard let index = list.firstIndex(where: { $0.isSame(as: reference) }) else {
                    throw Refusal(addition: nil, removal: .absent(reference))
                }
                list.remove(at: index)
                current[workspace.id.rawValue] = list.isEmpty ? nil : list
                return current.isEmpty ? nil : try QueueStore.encode(current)
            }
        } catch let refusal as Refusal {
            guard refusal.removal != nil else { throw refusal }
            let inferred = WorkspaceReferenceInference.references(for: workspace, jiraSite: nil)
            if let found = inferred.first(where: { $0.isSame(as: reference) }) { return .fromBranch(found) }
            return .absent(reference)
        }
        return .removed(before ?? reference)
    }
}
