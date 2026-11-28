import Foundation
import Observation
import Core

struct EnvironmentRow: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var value: String
    var isSecret: Bool
}

@MainActor
@Observable
final class CustomAgentsModel {
    private(set) var list = CustomAgentList()
    private(set) var isLoaded = false
    private(set) var saveFailure: String?
    private(set) var answers: [CustomAgentID: CustomAgentProbe.Answer] = [:]
    private(set) var testing: Set<CustomAgentID> = []

    var agents: [CustomAgent] { list.agents }

    func load(from store: Store?) async {
        guard !isLoaded, let store else { return }
        list = await CustomAgentList.load(from: store)
        isLoaded = true
    }

    func dismissSaveFailure() {
        saveFailure = nil
    }

    func problems(for agent: CustomAgent) -> [String] {
        list.problems(with: agent)
    }

    func status(of agent: CustomAgent) -> String {
        CustomAgentWording.status(of: agent)
    }

    func isTesting(_ agent: CustomAgent) -> Bool {
        testing.contains(agent.id)
    }

    func answer(for agent: CustomAgent) -> CustomAgentProbe.Answer? {
        answers[agent.id]
    }

    func storeSecret(_ value: String, as variable: String, for agent: CustomAgent) -> CustomAgent? {
        do {
            return try agent.storingSecret(value, as: variable, in: .keychain())
        } catch {
            saveFailure = CustomAgentWording.secretNotStored(variable)
            return nil
        }
    }

    func save(_ agent: CustomAgent, in store: Store?) {
        change(in: store) { $0.save(agent) }
    }

    func agent(_ agent: CustomAgent, with rows: [EnvironmentRow]) -> CustomAgent {
        var built = agent
        built.environment = rows.reduce(into: [:]) { values, row in
            values[row.name.trimmingCharacters(in: .whitespaces)] = row.isSecret && !row.value.hasPrefix(CustomAgent.keychainPrefix)
                ? CustomAgent.keychainPrefix + agent.secretReference(for: row.name)
                : row.value
        }
        return built
    }

    func test(_ agent: CustomAgent, rows: [EnvironmentRow]) async {
        await test(self.agent(agent, with: rows.map { row in
            var plain = row
            plain.isSecret = false
            return plain
        }))
    }

    func commit(_ agent: CustomAgent, rows: [EnvironmentRow], in store: Store?) {
        var stored = self.agent(agent, with: rows)
        for row in rows where row.isSecret && !row.value.hasPrefix(CustomAgent.keychainPrefix) {
            guard let secured = storeSecret(row.value, as: row.name.trimmingCharacters(in: .whitespaces), for: stored) else { return }
            stored = secured
        }
        save(stored, in: store)
    }

    static func rows(of agent: CustomAgent) -> [EnvironmentRow] {
        agent.environment.keys.sorted().map { name in
            let value = agent.environment[name] ?? ""
            return EnvironmentRow(name: name, value: value, isSecret: value.hasPrefix(CustomAgent.keychainPrefix))
        }
    }

    func delete(_ agent: CustomAgent, in store: Store?) {
        do {
            try agent.forgettingSecrets(in: .keychain())
        } catch {
            saveFailure = CustomAgentWording.secretsNotForgotten(agent.name)
        }
        change(in: store) { $0.delete(id: agent.id) }
    }

    func test(_ agent: CustomAgent) async {
        testing.insert(agent.id)
        answers[agent.id] = nil
        let answer = await CustomAgentProbe.handshake(agent)
        answers[agent.id] = answer
        testing.remove(agent.id)
    }

    private func change(in store: Store?, _ edit: (inout CustomAgentList) -> Void) {
        guard isLoaded, let store else {
            saveFailure = CustomAgentWording.notSaved
            return
        }
        var next = list
        edit(&next)
        let previous = list
        list = next
        Task {
            do {
                try await next.save(to: store)
                saveFailure = nil
                ComposerModelCatalog.shared.refresh()
            } catch {
                list = previous
                saveFailure = CustomAgentWording.notSaved
            }
        }
    }
}
