import AppKit
import Core
import Foundation
import Observation

@MainActor
@Observable
final class AutomationModel {
    static let shared = AutomationModel()

    private(set) var automations: [Automation] = []
    private(set) var runs: [AutomationRun] = []
    private(set) var projects: [Repo] = []
    private(set) var presets: [ModelPreset] = []
    private(set) var isLoaded = false

    @ObservationIgnored private(set) var keeper: AutomationKeeper?
    @ObservationIgnored private var store: Store?
    @ObservationIgnored private var watching: [Task<Void, Never>] = []
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?

    func start(store: Store, runner: QueueRunner) {
        guard keeper == nil else { return }
        let keeper = AutomationKeeper(store: store, enqueue: { await runner.add($0) })
        self.keeper = keeper
        self.store = store
        watching.append(Task.detached(priority: .utility) { await keeper.run() })
        watching.append(Task { [weak self] in
            await self?.refresh()
            for await _ in store.changes(of: [.settings, .repos]) {
                await self?.refresh()
            }
        })
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { await keeper.woke() }
        }
    }

    func refresh() async {
        guard let store else { return }
        automations = await AutomationStore.load(from: store)
        runs = await AutomationRunLog.load(from: store)
        projects = ((try? await store.repos()) ?? []).filter { !$0.hidden }
        presets = await ModelPresetList.load(from: store).presets
        isLoaded = true
    }

    func seed(automations: [Automation], runs: [AutomationRun], projects: [Repo], presets: [ModelPreset] = []) {
        self.automations = automations
        self.runs = runs
        self.projects = projects
        self.presets = presets
        isLoaded = true
    }

    func project(of automation: Automation) -> Repo? {
        projects.first { $0.id == automation.projectID }
    }

    func history(of id: AutomationID) -> [AutomationRun] {
        runs.filter { $0.automationID == id }.reversed()
    }

    func last(of id: AutomationID) -> AutomationRun? {
        history(of: id).first
    }

    var tonight: [(Automation, Date)] {
        AutomationUpcoming.tonight(automations, now: Date())
    }

    func save(_ draft: AutomationDraft) async -> String? {
        guard let store else { return AutomationKeeper.notReady }
        let original = draft.id.flatMap { id in automations.first { $0.id == id } }
        let made: Automation
        switch draft.automation(replacing: original, now: Date()) {
        case .failure(let refusal): return refusal.sentence
        case .success(let built): made = built
        }
        do {
            try await AutomationStore.change(in: store) { list in
                if let index = list.firstIndex(where: { $0.id == made.id }) {
                    list[index] = made
                } else {
                    list.append(made)
                }
            }
        } catch {
            return error.readableMessage
        }
        await refresh()
        return nil
    }

    func setEnabled(_ id: AutomationID, _ enabled: Bool) {
        guard var draft = automations.first(where: { $0.id == id }).map(AutomationDraft.init) else { return }
        draft.enabled = enabled
        Task { _ = await save(draft) }
    }

    func delete(_ id: AutomationID) {
        guard let store else { return }
        Task {
            _ = try? await AutomationStore.change(in: store) { list in list.removeAll { $0.id == id } }
            await AutomationRunLog.forget(id, in: store)
            await refresh()
        }
    }

    func runNow(_ id: AutomationID) async -> String? {
        guard let keeper else { return AutomationKeeper.notReady }
        defer { Task { await refresh() } }
        switch await keeper.runNow(id) {
        case .failure(let refusal): return refusal.sentence
        case .success: return nil
        }
    }
}
