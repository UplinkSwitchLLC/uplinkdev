import Foundation

public enum AgentModelMemory {
    public static let listedOnRequest: Set<AgentKind> = [.openCode, .custom]

    struct Remembered: Codable {
        struct Effort: Codable {
            var level: String
            var label: String
        }

        var model: String
        var displayName: String
        var isDefault: Bool
        var efforts: [Effort]
        var defaultEffort: String
    }

    static func key(_ kind: AgentKind) -> String {
        "agents.models.\(kind.rawValue)"
    }

    public static func decode(_ raw: String?) -> [AgentModel] {
        guard let raw, let data = raw.data(using: .utf8),
              let rows = try? JSONDecoder().decode([Remembered].self, from: data) else { return [] }
        return rows.map { row in
            AgentModel(
                id: row.model, displayName: row.displayName, isDefault: row.isDefault,
                supportedEfforts: row.efforts.map { AgentModelEffort(id: $0.level, label: $0.label) },
                defaultEffort: row.defaultEffort
            )
        }
    }

    public static func encode(_ models: [AgentModel]) -> String? {
        let rows = models.filter { !GatewayModelName.isGateway($0.id) }.map { model in
            Remembered(
                model: model.id, displayName: model.displayName, isDefault: model.isDefault,
                efforts: model.supportedEfforts.map { Remembered.Effort(level: $0.id, label: $0.label) },
                defaultEffort: model.defaultEffort
            )
        }
        guard !rows.isEmpty, let data = try? JSONEncoder().encode(rows) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(_ kind: AgentKind, from store: Store?) async -> [AgentModel] {
        guard let store else { return [] }
        return decode(try? await store.setting(key(kind)))
    }

    public static func save(_ models: [AgentModel], for kind: AgentKind, in store: Store?) async {
        guard let store, let encoded = encode(models) else { return }
        try? await store.setSetting(key(kind), encoded)
    }

    public static func sentence(for kind: AgentKind, remembered: Int) -> String {
        let count = remembered == 0
            ? "No models are remembered for \(kind.label) yet."
            : "\(remembered) \(remembered == 1 ? "model is" : "models are") remembered for \(kind.label)."
        return count + " UplinkDev asks \(kind.label) for its list only when you press Fetch or start a chat with it, "
            + "because asking means starting it."
    }
}

public enum KiloModelList {
    public static let arguments = ["models"]
    public static let timeout: Duration = .seconds(30)

    public static func read(_ output: String) -> [AgentModel] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { line -> AgentModel? in
            let name = line.trimmingCharacters(in: .whitespaces)
            guard name.contains("/"), !name.contains(" "), seen.insert(name).inserted else { return nil }
            return AgentModel(id: name, displayName: name)
        }
    }

    public static func fetch(store: Store?) async throws -> [AgentModel] {
        await LoginShellPath.ready()
        let stored = try await store?.setting(AgentCatalog.executablePathSettingKey(.kilo))
        let result = try await Shell.run(
            AgentCatalog.executable(for: .kilo, override: stored), arguments,
            cwd: AgentScratchDirectory.current(), timeout: timeout
        )
        return read(result.stdout)
    }
}
