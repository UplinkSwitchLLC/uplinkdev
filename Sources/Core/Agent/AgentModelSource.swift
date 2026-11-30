import Foundation

public struct AgentModelSource: Sendable {
    public let models: @Sendable () async throws -> [AgentModel]
    public let invalidate: @Sendable () async -> Void
    public let isInstalled: @Sendable () async -> Bool

    public static let alwaysInstalled: @Sendable () async -> Bool = { true }

    public init(
        models: @escaping @Sendable () async throws -> [AgentModel],
        invalidate: @escaping @Sendable () async -> Void,
        isInstalled: @escaping @Sendable () async -> Bool = AgentModelSource.alwaysInstalled
    ) {
        self.models = models
        self.invalidate = invalidate
        self.isInstalled = isInstalled
    }

    public func failure(of kind: AgentKind, because error: any Error) async -> ModelListFailure {
        ModelListFailure(kind: kind, error: error, agentIsInstalled: await isInstalled())
    }

    public static func kindsAwaitingModels(
        sources: [AgentKind: AgentModelSource],
        loaded: [AgentKind: [AgentModel]]
    ) -> [AgentKind] {
        AgentKind.runnable.filter { sources[$0] != nil && (loaded[$0] ?? []).isEmpty }
    }

    public static let gatewayKinds: [AgentKind] = [.claudeCode, .codex, .pi, .kilo, .openCode, .native]

    public func adding(_ extra: @escaping @Sendable () -> [AgentModel]) -> AgentModelSource {
        let own = models
        return AgentModelSource(
            models: {
                let offered = extra()
                do {
                    return AgentModelSource.merged(try await own(), offering: offered)
                } catch {
                    guard !offered.isEmpty else { throw error }
                    return offered
                }
            },
            invalidate: invalidate,
            isInstalled: isInstalled
        )
    }

    public static func merged(_ listed: [AgentModel], offering offered: [AgentModel]) -> [AgentModel] {
        var seen = Set<String>()
        return (listed + offered).filter { seen.insert($0.id).inserted }
    }

    public static func live(
        store: Store? = nil,
        accounts: [AgentKind: AgentAccountHome] = [:],
        gateway: GatewayService? = nil
    ) -> [AgentKind: AgentModelSource] {
        let offered: @Sendable () -> [AgentModel] = { gateway?.agentModels() ?? [] }
        var sources = cliSources(store: store, accounts: accounts, gatewayModels: offered)
        for kind in AgentModelMemory.listedOnRequest {
            guard let probing = sources[kind] else { continue }
            sources[kind] = AgentModelSource(
                models: { await AgentModelMemory.load(kind, from: store) },
                invalidate: {},
                isInstalled: probing.isInstalled
            )
        }
        for kind in gatewayKinds {
            let own = sources[kind] ?? gatewayOnly(kind, store: store)
            sources[kind] = own.adding(offered)
        }
        return sources
    }

    private static func gatewayOnly(_ kind: AgentKind, store: Store?) -> AgentModelSource {
        let installed: @Sendable () async -> Bool = { await isInstalled(kind, store: store) }
        let noModels: @Sendable () async throws -> [AgentModel] = { [] }
        let nothing: @Sendable () async -> Void = {}
        return AgentModelSource(
            models: noModels, invalidate: nothing, isInstalled: kind == .native ? alwaysInstalled : installed
        )
    }

    static func cliSources(
        store: Store?,
        accounts: [AgentKind: AgentAccountHome],
        gatewayModels: @escaping @Sendable () -> [AgentModel] = CustomAgentModelCatalog.noGateway
    ) -> [AgentKind: AgentModelSource] {
        let claude = ClaudeModelSource.live(path: accounts[.claudeCode]?.identityPath.path)
        let codex = CodexModelCatalog.live(account: accounts[.codex])
        let grok = GrokModelCatalog.live(store: store, account: accounts[.grok])
        let antigravity = AntigravityModelCatalog.live(store: store)
        let kilo = AgentModelCache<AgentModel>(fetch: { try await KiloModelList.fetch(store: store) })
        let pi = PiModelCatalog.live(store: store)
        let openCode = OpenCodeModelCatalog.live(store: store, account: accounts[.openCode])
        let custom = CustomAgentModelCatalog.live(store: store, gatewayModels: gatewayModels)
        return [
            .claudeCode: AgentModelSource(
                models: { try await claude.models() },
                invalidate: { await claude.invalidate() }
            ),
            .codex: AgentModelSource(
                models: { try await codex.models().map(\.agentModel) },
                invalidate: { await codex.invalidate() },
                isInstalled: { await isInstalled(.codex, store: store) }
            ),
            .grok: AgentModelSource(
                models: { try await grok.models().map(\.agentModel) },
                invalidate: { await grok.invalidate() },
                isInstalled: { await isInstalled(.grok, store: store) }
            ),
            .antigravity: AgentModelSource(
                models: { try await antigravity.models() },
                invalidate: { await antigravity.invalidate() },
                isInstalled: { await isInstalled(.antigravity, store: store) }
            ),
            .kilo: AgentModelSource(
                models: { try await kilo.models() },
                invalidate: { await kilo.invalidate() },
                isInstalled: { await isInstalled(.kilo, store: store) }
            ),
            .pi: AgentModelSource(
                models: { try await pi.models() },
                invalidate: { await pi.invalidate() },
                isInstalled: { await isInstalled(.pi, store: store) }
            ),
            .openCode: AgentModelSource(
                models: { try await openCode.models().map(\.agentModel) },
                invalidate: { await openCode.invalidate() },
                isInstalled: { await isInstalled(.openCode, store: store) }
            ),
            .custom: AgentModelSource(
                models: { await custom.models() },
                invalidate: { await custom.invalidate() },
                isInstalled: { await CustomAgentList.anyInstalled(in: store) }
            ),
        ]
    }

    public static func fetchNow(
        _ kind: AgentKind,
        store: Store?,
        accounts: [AgentKind: AgentAccountHome] = [:],
        gateway: GatewayService? = nil
    ) async throws -> [AgentModel] {
        let offered: @Sendable () -> [AgentModel] = { gateway?.agentModels() ?? [] }
        guard let probing = cliSources(store: store, accounts: accounts, gatewayModels: offered)[kind] else { return [] }
        await probing.invalidate()
        let models = try await probing.models()
        await AgentModelMemory.save(models, for: kind, in: store)
        return models
    }

    public static func followsExecutablePath(_ kind: AgentKind) -> Bool {
        switch kind {
        case .grok, .antigravity, .kilo, .openCode, .pi: true
        case .claudeCode, .codex, .cursor, .native, .custom: false
        }
    }

    private static func isInstalled(_ kind: AgentKind, store: Store?) async -> Bool {
        let overrides = await AgentCatalog.executablePathOverrides(in: store)
        let custom = kind == .custom ? await CustomAgentList.anyInstalled(in: store) : false
        return await AgentCatalog.installedKinds(overrides: overrides, customInstalled: custom).contains(kind)
    }
}
