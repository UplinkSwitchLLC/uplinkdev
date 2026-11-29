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
        let now = Date()
        do {
            let saved = try await AutomationStore.change(in: store) { list -> Result<Automation, AutomationRefusal> in
                let index = draft.id.flatMap { id in list.firstIndex { $0.id == id } }
                if draft.id != nil, index == nil {
                    return .failure(AutomationRefusal("This automation was deleted while it was open. Close the editor."))
                }
                let made = draft.automation(replacing: index.map { list[$0] }, now: now)
                if case .success(let automation) = made {
                    if let index { list[index] = automation } else { list.append(automation) }
                }
                return made
            }
            await refresh()
            if case .failure(let refusal) = saved { return refusal.sentence }
            return nil
        } catch {
            return error.readableMessage
        }
    }

    func setEnabled(_ id: AutomationID, _ enabled: Bool) {
        guard let store else { return }
        let now = Date()
        Task {
            _ = try? await AutomationStore.change(in: store) { list in
                guard let index = list.firstIndex(where: { $0.id == id }), list[index].enabled != enabled else { return }
                list[index].enabled = enabled
                if enabled { list[index].reschedule(after: now) }
            }
            await refresh()
        }
    }

    func delete(_ id: AutomationID) {
        guard let store else { return }
        Task {
            if (try? await AutomationStore.change(in: store) { list in list.removeAll { $0.id == id } }) != nil {
                await AutomationRunLog.forget(id, in: store)
            }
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
