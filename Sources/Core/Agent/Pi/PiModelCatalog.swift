import Foundation

public actor PiModelCatalog {
    public static let freshness = AgentModelCache<AgentModel>.freshness
    public static let defaultEffort = "medium"
    static let reasoningLevels = ["off", "minimal", "low", "medium", "high"]

    private let cache: AgentModelCache<AgentModel>

    public var fetchCount: Int { get async { await cache.fetchCount } }

    public init(
        fetch: @escaping @Sendable () async throws -> [AgentModel],
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        cache = AgentModelCache(fetch: fetch, now: now)
    }

    public static func live(
        cwd: String = AgentScratchDirectory.current(),
        store: Store? = nil,
        makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = PiClient.spawn
    ) -> PiModelCatalog {
        PiModelCatalog(fetch: {
            await LoginShellPath.ready()
            let stored = try await store?.setting(AgentCatalog.executablePathSettingKey(.pi))
            let client = PiClient(
                configuration: PiClient.Configuration(
                    executable: AgentCatalog.executable(for: .pi, override: stored),
                    cwd: cwd,
                    ephemeral: true
                ),
                makeProcess: makeProcess
            )
            await client.start()
            defer { Task { await client.stop() } }
            let listed = try await client.send("get_available_models")
            let state = try? await client.send("get_state")
            return models(from: listed, current: state?["model"])
        })
    }

    public func models() async throws -> [AgentModel] {
        try await cache.models()
    }

    public func invalidate() async {
        await cache.invalidate()
    }

    public var lastKnown: [AgentModel] { get async { await cache.lastKnown } }

    public static func models(from data: JSONValue, current: JSONValue? = nil) -> [AgentModel] {
        let currentID = current.flatMap(qualifiedName)
        var seen: Set<String> = []
        return (data["models"]?.arrayValue ?? []).compactMap { model -> AgentModel? in
            guard let id = qualifiedName(model), seen.insert(id).inserted else { return nil }
            let name = model["name"]?.stringValue ?? model["id"]?.stringValue ?? id
            let provider = model["provider"]?.stringValue ?? ""
            let levels = efforts(for: model)
            return AgentModel(
                id: id,
                displayName: provider.isEmpty ? name : "\(name) (\(provider))",
                isDefault: id == currentID,
                supportedEfforts: levels.map { AgentModelEffort(id: $0, label: label(for: $0)) },
                defaultEffort: levels.contains(defaultEffort) ? defaultEffort : levels.last ?? ""
            )
        }
    }

    static func qualifiedName(_ model: JSONValue) -> String? {
        guard let id = model["id"]?.stringValue, !id.isEmpty else { return nil }
        guard let provider = model["provider"]?.stringValue, !provider.isEmpty else { return id }
        return "\(provider)/\(id)"
    }

    static func efforts(for model: JSONValue) -> [String] {
        guard model["reasoning"]?.boolValue == true else { return [] }
        guard let map = model["thinkingLevelMap"]?.objectValue else { return reasoningLevels }
        return PiClient.thinkingLevels.filter { level in
            guard let value = map[level] else { return false }
            return !value.isNull
        }
    }

    static func label(for level: String) -> String {
        switch level {
        case "xhigh": "Extra high"
        default: level.prefix(1).uppercased() + level.dropFirst()
        }
    }
}
