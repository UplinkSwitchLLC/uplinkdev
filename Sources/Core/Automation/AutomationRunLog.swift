import Foundation

public enum AutomationRunLog {
    public static let key = "automations.runs"
    public static let cap = 100

    public static func load(from store: Store) async -> [AutomationRun] {
        QueueStore.decode([AutomationRun].self, try? await store.setting(key)) ?? []
    }

    public static func runs(of id: AutomationID, from store: Store) async -> [AutomationRun] {
        await load(from: store).filter { $0.automationID == id }
    }

    public static func latest(in runs: [AutomationRun]) -> [AutomationID: AutomationRun] {
        var found: [AutomationID: AutomationRun] = [:]
        for run in runs where (found[run.automationID]?.decidedAt ?? .distantPast) <= run.decidedAt {
            found[run.automationID] = run
        }
        return found
    }

    public static func append(_ added: [AutomationRun], to store: Store) async {
        guard !added.isEmpty else { return }
        _ = try? await store.updateSetting(key) { raw in
            try QueueStore.encode(capped((QueueStore.decode([AutomationRun].self, raw) ?? []) + added))
        }
    }

    public static func forget(_ id: AutomationID, in store: Store) async {
        _ = try? await store.updateSetting(key) { raw in
            try QueueStore.encode((QueueStore.decode([AutomationRun].self, raw) ?? []).filter { $0.automationID != id })
        }
    }

    public static func capped(_ runs: [AutomationRun]) -> [AutomationRun] {
        var kept: [AutomationID: Int] = [:]
        var result: [AutomationRun] = []
        for run in runs.reversed() {
            let count = kept[run.automationID, default: 0]
            guard count < cap else { continue }
            kept[run.automationID] = count + 1
            result.append(run)
        }
        return result.reversed()
    }
}
