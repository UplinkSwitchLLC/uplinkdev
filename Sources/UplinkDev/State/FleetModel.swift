import Core
import Foundation
import Observation

@MainActor
@Observable
final class FleetModel {
    static let shared = FleetModel()

    private(set) var snapshot = QueueSnapshot()
    private(set) var rows: [FleetRow] = []
    private(set) var totals = FleetTotals()
    private(set) var sinceLine = ""
    private(set) var projects: [Repo] = []
    private(set) var presets: [ModelPreset] = []
    private(set) var trouble: String?
    var opened: [FleetRowKey: String] = [:]
    var part = FleetPart.briefing
    var isShowing = false {
        didSet { if isShowing, !oldValue { Task { await refresh() } } }
    }

    @ObservationIgnored private(set) var runner: QueueRunner?
    @ObservationIgnored private var store: Store?
    @ObservationIgnored private var forges: [WorkspaceID: FleetForge] = [:]
    @ObservationIgnored private var watching: [Task<Void, Never>] = []

    var isWorking: Bool { snapshot.isWorking }

    func start(app: AppModel, store: Store) {
        guard runner == nil else { return }
        let runner = QueueRunner(store: store, effects: app.queueEffects(on: store))
        self.runner = runner
        self.store = store
        watching.append(Task.detached(priority: .utility) { await runner.run() })
        watching.append(Task { [weak self] in
            await self?.refresh()
            for await _ in store.changes(of: [.settings, .workspaces, .sessions]) {
                try? await Task.sleep(for: .seconds(1))
                await self?.refresh()
            }
        })
    }

    func refresh() async {
        guard let runner, let store else { return }
        snapshot = await runner.snapshot()
        guard isShowing else { return }
        projects = (try? await store.repos()) ?? []
        presets = await ModelPresetList.load(from: store).presets
        let now = Date()
        var input = await FleetBriefing.gather(snapshot, store: store, now: now, forges: forges)
        rows = FleetBriefing.rows(input)
        if await readForges(for: rows, in: input) {
            input.forges = forges
            rows = FleetBriefing.rows(input)
        }
        totals = FleetBriefing.totals(snapshot.queue, results: snapshot.results, rows: rows)
        sinceLine = FleetBriefing.sinceLine(snapshot.queue.settings.lastSeen, now: now)
    }

    private func readForges(for rows: [FleetRow], in input: FleetInput) async -> Bool {
        var changed = false
        for row in rows {
            guard let id = row.workspaceID, forges[id] == nil, let workspace = input.workspaces[id] else { continue }
            forges[id] = await FleetBriefing.forge(for: workspace)
            changed = true
        }
        return changed
    }

    func movesOnLimit(for workspace: WorkspaceID?) async -> Bool {
        guard let workspace, let runner else { return false }
        guard await runner.owns(workspace) else { return false }
        return await runner.movesOnLimit()
    }

    func perform(_ work: @escaping @Sendable (QueueRunner) async -> Void) {
        guard let runner else { return }
        Task {
            await work(runner)
            await refresh()
        }
    }

    func add(_ task: QueuedTask) async -> String? {
        guard let runner else { return "The queue is not running yet." }
        defer { Task { await refresh() } }
        switch await runner.add(task) {
        case .failure(let refusal): return refusal.sentence
        case .success: return nil
        }
    }

    func openPullRequest(_ row: FleetRow, title: String, body: String) async -> String? {
        guard let id = row.workspaceID, let store, let workspace = try? await store.workspace(id: id) else {
            return "That workspace is no longer in UplinkDev."
        }
        switch await FleetPullRequest.open(in: workspace, title: title, body: body) {
        case .failure(let trouble): return trouble.sentence
        case .success(let url):
            opened[row.id] = url
            forges[id] = nil
            await refresh()
            return nil
        }
    }

    func task(_ id: QueuedTaskID?) -> QueuedTask? {
        id.flatMap { snapshot.queue.task($0) }
    }
}
