import Foundation
import Observation
import Core

@MainActor
@Observable
final class MCPHubModel {
    static let shared = MCPHubModel()

    private(set) var hub = MCPHub()
    private(set) var isLoaded = false
    private(set) var saveFailure: String?
    private(set) var answers: [MCPServerID: MCPServerProbe.Answer] = [:]
    private(set) var testing: Set<MCPServerID> = []
    private(set) var selections: [WorkspaceID: MCPWorkspaceSelection] = [:]
    private(set) var candidates: [MCPServerCandidate] = []
    private(set) var isScanning = false
    @ObservationIgnored private var store: Store?

    var servers: [MCPServerDefinition] { hub.servers }

    func load(from store: Store?, workspaces: [WorkspaceID] = []) async {
        guard let store else { return }
        self.store = store
        if !isLoaded {
            hub = await MCPHub.load(from: store)
            isLoaded = true
        }
        for workspace in workspaces where selections[workspace] == nil {
            selections[workspace] = await MCPWorkspaceSelection.load(for: workspace, from: store)
        }
    }

    func reload(from store: Store) async {
        self.store = store
        hub = await MCPHub.load(from: store)
        isLoaded = true
    }

    func seed(_ hub: MCPHub, candidates: [MCPServerCandidate] = []) {
        self.hub = hub
        self.candidates = candidates
        isLoaded = true
    }

    func dismissSaveFailure() {
        saveFailure = nil
    }

    func problems(for server: MCPServerDefinition) -> [String] {
        hub.problems(with: server)
    }

    func skips(for server: MCPServerDefinition) -> String? {
        MCPHubWording.skipLine(MCPHarness.predictedSkips(for: server))
    }

    func server(_ draft: MCPServerDraft, with rows: [EnvironmentRow]) -> MCPServerDefinition {
        let probe = draft.server(values: [:])
        return draft.server(values: rows.reduce(into: [:]) { values, row in
            let name = row.name.trimmingCharacters(in: .whitespaces)
            values[name] = row.isSecret && MCPServerDefinition.reference(in: row.value) == nil
                ? MCPServerDefinition.keychainPrefix + probe.secretReference(for: name)
                : row.value
        })
    }

    static func rows(of server: MCPServerDefinition) -> [EnvironmentRow] {
        let values = server.transport.values
        return values.keys.sorted().map { name in
            let value = values[name] ?? ""
            return EnvironmentRow(name: name, value: value, isSecret: MCPServerDefinition.reference(in: value) != nil)
        }
    }

    func commit(_ draft: MCPServerDraft, rows: [EnvironmentRow]) {
        var stored = server(draft, with: rows)
        for row in rows where row.isSecret && MCPServerDefinition.reference(in: row.value) == nil {
            let name = row.name.trimmingCharacters(in: .whitespaces)
            do {
                stored = try stored.storingSecret(row.value, as: name, in: .keychain())
            } catch {
                saveFailure = MCPHubWording.secretNotStored(name)
                return
            }
        }
        change { $0.save(stored) }
    }

    func setEnabled(_ server: MCPServerDefinition, _ isEnabled: Bool) {
        var changed = server
        changed.isEnabled = isEnabled
        change { $0.save(changed) }
    }

    func delete(_ server: MCPServerDefinition) {
        do {
            try server.forgettingSecrets(in: .keychain())
        } catch {
            saveFailure = MCPHubWording.secretsNotForgotten(server.name)
        }
        change { $0.delete(id: server.id) }
    }

    func isTesting(_ id: MCPServerID) -> Bool { testing.contains(id) }

    func answer(for id: MCPServerID) -> MCPServerProbe.Answer? { answers[id] }

    func test(_ draft: MCPServerDraft, rows: [EnvironmentRow]) async {
        let plain = draft.server(values: rows.reduce(into: [:]) { $0[$1.name.trimmingCharacters(in: .whitespaces)] = $1.value })
        testing.insert(draft.id)
        answers[draft.id] = nil
        answers[draft.id] = await MCPServerProbe.test(plain, secrets: .keychain())
        testing.remove(draft.id)
    }

    func scan(projects: [String]) async {
        isScanning = true
        let home = NSHomeDirectory()
        candidates = await Task.detached { MCPServerImport.candidates(home: home, projects: projects) }.value
        isScanning = false
    }

    func isListed(_ candidate: MCPServerCandidate) -> Bool {
        hub.isNameTaken(candidate.name)
    }

    func importCandidates(_ chosen: [MCPServerCandidate]) {
        do {
            let next = try MCPServerImport.importing(chosen, into: hub, secrets: .keychain())
            let added = next.servers.filter { hub.server(id: $0.id) == nil }
            change { current in
                for server in added {
                    var named = server
                    named.name = MCPServerImport.freeName(for: server.name, in: current)
                    current.save(named)
                }
            }
        } catch {
            saveFailure = MCPHubWording.secretNotStored(chosen.first?.name ?? "")
        }
    }

    func uses(_ server: MCPServerDefinition, in workspace: WorkspaceID) -> Bool {
        (selections[workspace] ?? MCPWorkspaceSelection()).uses(server)
    }

    func set(_ server: MCPServerDefinition, on: Bool, in workspace: WorkspaceID) {
        guard let store else {
            saveFailure = MCPHubWording.notSaved
            return
        }
        Task {
            let current = await MCPWorkspaceSelection.load(for: workspace, from: store)
            let next = current.setting(server, on: on)
            selections[workspace] = next
            do {
                try await next.save(for: workspace, to: store)
            } catch {
                selections[workspace] = current
                saveFailure = MCPHubWording.notSaved
            }
        }
    }

    private func change(_ edit: @escaping @Sendable (inout MCPHub) -> Void) {
        guard isLoaded, let store else {
            saveFailure = MCPHubWording.notSaved
            return
        }
        var next = hub
        edit(&next)
        let previous = hub
        hub = next
        Task {
            do {
                let raw = try await store.updateSetting(MCPHub.key) { raw in
                    var current = MCPHub.decode(raw)
                    edit(&current)
                    return current.encoded()
                }
                hub = MCPHub.decode(raw)
                saveFailure = nil
            } catch {
                hub = previous
                saveFailure = MCPHubWording.notSaved
            }
        }
    }
}
