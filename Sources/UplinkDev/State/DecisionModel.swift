import Core
import Foundation
import Observation

@MainActor
@Observable
final class DecisionModel {
    static let shared = DecisionModel()

    private(set) var open: [DecisionCardReading] = []
    private(set) var waitingWorkspaceIDs: Set<WorkspaceID> = []
    private(set) var answering: Set<DecisionID> = []
    private(set) var trouble: [DecisionID: String] = [:]

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var store: Store?
    @ObservationIgnored private var announced: Set<DecisionID>?
    @ObservationIgnored private var watching: [Task<Void, Never>] = []

    static let sweepInterval: Duration = .seconds(30)

    func start(app: AppModel, store: Store) {
        guard self.store == nil else { return }
        self.app = app
        self.store = store
        watching.append(Task { [weak self] in
            await self?.sweep()
            for await _ in store.changes(of: [.settings, .workspaces, .sessions]) {
                try? await Task.sleep(for: .milliseconds(300))
                await self?.reload()
            }
        })
        watching.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.sweepInterval)
                await self?.sweep()
            }
        })
    }

    func cards(in sessionID: SessionID) -> [DecisionCardReading] {
        open.filter { $0.sessionID == sessionID }
    }

    func isWaiting(_ workspaceID: WorkspaceID) -> Bool {
        waitingWorkspaceIDs.contains(workspaceID)
    }

    func answer(_ id: DecisionID, option: String?, text: String?) {
        guard let store, !answering.contains(id) else { return }
        answering.insert(id)
        trouble[id] = nil
        Task {
            let outcome = await DecisionDesk.answer(
                id, option: option, text: text, by: .owner, from: .ownerClient, store: store, deliver: deliverer
            )
            answering.remove(id)
            if case .failure(let refusal) = outcome { trouble[id] = refusal.sentence }
            await reload()
        }
    }

    private var deliverer: WorkspaceMessageDelivering {
        { [weak app] message in
            guard let app else { return .refused(AppNotReady.stillStartingUp.localizedDescription) }
            return await app.deliverWorkspaceMessage(message)
        }
    }

    private func sweep() async {
        guard let store else { return }
        _ = await DecisionDesk.expireDue(store: store, deliver: deliverer)
        await DecisionTidy.withdrawOrphans(in: store)
        await reload()
    }

    func reload() async {
        guard let store, let app else { return }
        let now = Date()
        let live = await DecisionBook.all(in: store).filter { $0.isOpen(at: now) }.sorted { $0.createdAt > $1.createdAt }
        var readings: [DecisionCardReading] = []
        for decision in live {
            let workspace = app.workspaces.first { $0.id == decision.workspaceID }
            let project = workspace.flatMap { row in app.repos.first { $0.id == row.repoID } }
            let chat = try? await store.session(id: decision.sessionID)
            readings.append(DecisionCardReading(
                decision, workspace: workspace?.name ?? "", project: project?.name, chat: chat?.title, now: now
            ))
        }
        if open != readings { open = readings }
        let waiting = Set(live.map(\.workspaceID))
        if waitingWorkspaceIDs != waiting { waitingWorkspaceIDs = waiting }
        trouble = trouble.filter { id, _ in live.contains { $0.id == id } }
        announce(live, in: app)
    }

    private func announce(_ live: [Decision], in app: AppModel) {
        let ids = Set(live.map(\.id))
        defer { announced = (announced ?? []).union(ids).intersection(ids) }
        guard let seen = announced else { return }
        for decision in live where !seen.contains(decision.id) {
            guard let workspace = app.workspaces.first(where: { $0.id == decision.workspaceID }) else { continue }
            NotificationService.shared.decisionAsked(workspace: workspace, sessionID: decision.sessionID, question: decision.question)
        }
    }
}
