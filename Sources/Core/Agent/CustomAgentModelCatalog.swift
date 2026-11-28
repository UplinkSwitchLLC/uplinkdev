import Foundation

public actor CustomAgentModelCatalog {
    public typealias Discover = @Sendable (CustomAgent) async throws -> [ACPModel]

    private struct Entry {
        let agent: CustomAgent
        let models: [ACPModel]
        let fetchedAt: Date
    }

    private let agents: @Sendable () async -> [CustomAgent]
    private let discover: Discover
    private let gatewayModels: @Sendable () -> [AgentModel]
    private let now: @Sendable () -> Date
    private var entries: [CustomAgentID: Entry] = [:]
    public private(set) var discoveryCount = 0

    public init(
        agents: @escaping @Sendable () async -> [CustomAgent],
        discover: @escaping Discover,
        gatewayModels: @escaping @Sendable () -> [AgentModel] = CustomAgentModelCatalog.noGateway,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.agents = agents
        self.discover = discover
        self.gatewayModels = gatewayModels
        self.now = now
    }

    public static let noGateway: @Sendable () -> [AgentModel] = { [] }

    public static func live(
        store: Store?,
        gatewayModels: @escaping @Sendable () -> [AgentModel] = CustomAgentModelCatalog.noGateway,
        cwd: String = AgentScratchDirectory.current(),
        makeClient: @escaping @Sendable (ACPClient.Configuration) -> ACPClient = ACPRunner.spawn
    ) -> CustomAgentModelCatalog {
        CustomAgentModelCatalog(
            agents: {
                guard let store else { return [] }
                await LoginShellPath.ready()
                return await CustomAgentList.load(from: store).agents.filter { $0.resolvedExecutable != nil }
            },
            discover: { agent in
                let dialect = ACPDialect.custom(agent)
                return try await ACPSessionModelCatalog.discover(
                    dialect: dialect,
                    executable: dialect.executable(override: nil),
                    cwd: cwd,
                    environment: dialect.environment(for: nil),
                    makeClient: makeClient
                )
            },
            gatewayModels: gatewayModels
        )
    }

    public func models() async -> [AgentModel] {
        var listed: [AgentModel] = []
        let offered = gatewayModels()
        for agent in await agents() {
            listed += await models(of: agent)
            guard agent.routesThroughGateway else { continue }
            listed += offered.compactMap { model in
                guard let name = GatewayModelName.name(in: model.id) else { return nil }
                return AgentModel(
                    id: CustomAgentModel.format(agent.id, model: model.id),
                    displayName: CustomAgentWording.modelName(agent: agent, model: "\(name) (gateway)")
                )
            }
        }
        return listed
    }

    public func invalidate() {
        entries.removeAll()
    }

    private func models(of agent: CustomAgent) async -> [AgentModel] {
        let found: [ACPModel]
        if let entry = entries[agent.id], entry.agent == agent,
           now().timeIntervalSince(entry.fetchedAt) < AgentModelCache<ACPModel>.freshness {
            found = entry.models
        } else {
            discoveryCount += 1
            found = (try? await discover(agent)) ?? []
            entries[agent.id] = Entry(agent: agent, models: found, fetchedAt: now())
        }
        guard !found.isEmpty else {
            return [AgentModel(id: CustomAgentModel.format(agent.id), displayName: agent.name, isDefault: true)]
        }
        return found.map { model in
            AgentModel(
                id: CustomAgentModel.format(agent.id, model: model.id),
                displayName: CustomAgentWording.modelName(agent: agent, model: model.displayName),
                isDefault: model.isDefault
            )
        }
    }
}
