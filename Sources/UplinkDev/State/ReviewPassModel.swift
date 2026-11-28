import Core
import Foundation
import Observation

@MainActor
@Observable
final class ReviewPassModel {
    static let shared = ReviewPassModel()

    private(set) var records: [ReviewLoopRecord] = []

    @ObservationIgnored private(set) var pass: ReviewPass?
    @ObservationIgnored private var watching: [Task<Void, Never>] = []

    func start(app: AppModel, store: Store) {
        guard pass == nil else { return }
        let seam = ReviewPassSeam(
            start: { [weak app] order, project, identity, origin in
                guard let app else { throw AppNotReady.stillStartingUp }
                return try await app.startWorkspaceForBridge(order, in: project, from: identity, origin: origin)
            },
            wake: { [weak app] chat in
                guard let app, let session = try? await store.session(id: chat) else { return }
                await app.wake([session])
            },
            archive: { [weak app] workspaceID in
                guard let app else { return AppNotReady.stillStartingUp.localizedDescription }
                return await app.archiveReviewer(workspaceID)
            }
        )
        let pass = ReviewPass(store: store, seam: seam, template: PromptOverrides().template(for: .review))
        self.pass = pass
        watching.append(Task.detached(priority: .utility) { await pass.run() })
        watching.append(Task { [weak self] in
            await self?.refresh()
            for await _ in store.changes(of: [.settings]) {
                await self?.refresh()
            }
        })
    }

    func refresh() async {
        records = await pass?.records() ?? []
    }

    func rows(for workspace: WorkspaceID) -> [ReviewLoopRow] {
        ReviewLoopSummary.rows(records, for: workspace)
    }

    func hasLoops(for workspace: WorkspaceID) -> Bool {
        records.contains { $0.involves(workspace) }
    }

    func stop(_ id: ReviewLoopID) {
        guard let pass else { return }
        Task {
            _ = await pass.stop(id)
            await refresh()
        }
    }
}

extension AppModel {
    func archiveReviewer(_ workspaceID: WorkspaceID) async -> String? {
        guard let workspace = workspaces.first(where: { $0.id == workspaceID }) else { return nil }
        switch await archive(workspace, deleteBranch: false, allowsConfirmation: false) {
        case .archived, .requested: return nil
        case .refused(let sentence): return sentence
        }
    }
}
