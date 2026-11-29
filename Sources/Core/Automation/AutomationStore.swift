import Foundation

public enum AutomationStore {
    public static let listKey = "automations.list"

    public static func load(from store: Store) async -> [Automation] {
        QueueStore.decode([Automation].self, try? await store.setting(listKey)) ?? []
    }

    public static func change<Value: Sendable>(
        in store: Store, _ body: @escaping @Sendable (inout [Automation]) throws -> Value
    ) async throws -> Value {
        let carried = AutomationCarry<Value>()
        _ = try await store.updateSetting(listKey) { raw in
            var list = QueueStore.decode([Automation].self, raw) ?? []
            carried.value = try body(&list)
            return try QueueStore.encode(list)
        }
        guard let value = carried.value else { throw AutomationRefusal("UplinkDev could not save the automations.") }
        return value
    }

    public static func advance(_ verdicts: [AutomationVerdict], in store: Store) async -> Set<AutomationID> {
        let moving = verdicts.filter { $0.before != $0.after }
        guard !moving.isEmpty else { return [] }
        return (try? await change(in: store) { list in Self.advanced(&list, by: moving) }) ?? []
    }

    static func advanced(_ list: inout [Automation], by verdicts: [AutomationVerdict]) -> Set<AutomationID> {
        var applied: Set<AutomationID> = []
        for verdict in verdicts {
            guard let index = list.firstIndex(where: { $0.id == verdict.before.id }), list[index] == verdict.before else { continue }
            list[index].nextRunAt = verdict.after.nextRunAt
            list[index].lastRunAt = verdict.after.lastRunAt
            applied.insert(verdict.before.id)
        }
        return applied
    }

    public static func find(_ query: String, in list: [Automation]) -> Result<Automation, AutomationRefusal> {
        let given = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let byID = list.first(where: { $0.id.rawValue == given }) { return .success(byID) }
        let named = list.filter { $0.name.caseInsensitiveCompare(given) == .orderedSame }
        if named.count == 1 { return .success(named[0]) }
        if named.count > 1 {
            return .failure(AutomationRefusal(
                "Several automations are called '\(WorkspaceMessage.oneLine(given))'. Name one by its id: "
                    + named.map(\.id.rawValue).joined(separator: ", ") + "."
            ))
        }
        return .failure(AutomationRefusal("There is no automation '\(WorkspaceMessage.oneLine(given))'. automation_list names them."))
    }
}

final class AutomationCarry<Value: Sendable>: @unchecked Sendable {
    var value: Value?
}
