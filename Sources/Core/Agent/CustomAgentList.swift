import Foundation

public struct CustomAgentList: Codable, Equatable, Sendable {
    public static let key = "agents.custom"

    public private(set) var agents: [CustomAgent]

    public init(agents: [CustomAgent] = []) {
        self.agents = agents
    }

    public func agent(id: CustomAgentID) -> CustomAgent? {
        agents.first { $0.id == id }
    }

    public func agent(forModel model: String) -> CustomAgent? {
        CustomAgentModel.parse(model).flatMap { agent(id: $0.agent) }
    }

    public mutating func add(_ agent: CustomAgent) {
        agents.append(agent)
    }

    public mutating func update(_ agent: CustomAgent) {
        guard let index = agents.firstIndex(where: { $0.id == agent.id }) else { return }
        agents[index] = agent
    }

    public mutating func save(_ agent: CustomAgent) {
        if self.agent(id: agent.id) == nil { add(agent) } else { update(agent) }
    }

    public mutating func delete(id: CustomAgentID) {
        agents.removeAll { $0.id == id }
    }

    public func problems(with agent: CustomAgent) -> [String] {
        var problems = CustomAgentWording.problems(with: agent)
        let name = agent.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, agents.contains(where: { $0.id != agent.id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            problems.append(CustomAgentWording.duplicateName(name))
        }
        return problems
    }

    public static func decode(_ raw: String?) -> CustomAgentList {
        guard let raw, let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode(CustomAgentList.self, from: data)
        else { return CustomAgentList() }
        return list
    }

    public func encoded() -> String? {
        guard !agents.isEmpty, let data = try? JSONEncoder().encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func load(from store: Store) async -> CustomAgentList {
        decode(try? await store.setting(key))
    }

    public func save(to store: Store) async throws {
        try await store.setSetting(Self.key, encoded())
    }

    public static func anyInstalled(in store: Store?) async -> Bool {
        guard let store else { return false }
        await LoginShellPath.ready()
        return await load(from: store).agents.contains { $0.resolvedExecutable != nil }
    }
}
