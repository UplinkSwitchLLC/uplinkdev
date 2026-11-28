import Foundation

public actor ACPSessionModelCatalog {
    private let cache: AgentModelCache<ACPModel>

    public var fetchCount: Int { get async { await cache.fetchCount } }

    public init(
        fetch: @escaping @Sendable () async throws -> [ACPModel],
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        cache = AgentModelCache(fetch: fetch, now: now)
    }

    public static func live(
        dialect: ACPDialect,
        cwd: String = AgentScratchDirectory.current(),
        store: Store? = nil,
        account: AgentAccountHome? = nil,
        makeClient: @escaping @Sendable (ACPClient.Configuration) -> ACPClient = ACPRunner.spawn
    ) -> ACPSessionModelCatalog {
        ACPSessionModelCatalog(fetch: {
            await LoginShellPath.ready()
            let stored = try await store?.setting(AgentCatalog.executablePathSettingKey(dialect.kind))
            return try await discover(
                dialect: dialect, executable: dialect.executable(override: stored), cwd: cwd,
                account: account, makeClient: makeClient
            )
        })
    }

    public static func discover(
        dialect: ACPDialect,
        executable: String,
        cwd: String,
        account: AgentAccountHome? = nil,
        environment: [String: String] = [:],
        makeClient: @escaping @Sendable (ACPClient.Configuration) -> ACPClient = ACPRunner.spawn
    ) async throws -> [ACPModel] {
        let client = makeClient(ACPClient.Configuration(
            dialect: dialect,
            executable: executable,
            cwd: cwd,
            account: account,
            extraEnvironment: environment
        ))
        defer { Task { await client.stop() } }
        try await client.start()
        let session = try await client.newSession(cwd: cwd)
        await client.closeSession(session.id)
        return session.models.isEmpty ? await client.advertisedModels() : session.models
    }

    public func models() async throws -> [ACPModel] {
        try await cache.models()
    }

    public func invalidate() async {
        await cache.invalidate()
    }

    public var lastKnown: [ACPModel] { get async { await cache.lastKnown } }
}
