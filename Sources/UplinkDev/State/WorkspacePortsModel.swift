import Core
import Foundation
import Observation

@MainActor
@Observable
final class WorkspacePortsModel {
    static let interval: Duration = .seconds(3)

    private(set) var rows: [WorkspacePortRow] = []
    private(set) var trouble: String?
    private(set) var hasRead = false

    func watch(_ workspaceID: WorkspaceID, store: Store?) async {
        guard let store else { return }
        while !Task.isCancelled {
            await refresh(workspaceID, store: store)
            try? await Task.sleep(for: Self.interval)
        }
    }

    func refresh(_ workspaceID: WorkspaceID, store: Store) async {
        let workspaces = (try? await store.workspaces()) ?? []
        let result = await ProcessCensus.ports(for: workspaces, databasePath: store.path)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let found):
            rows = WorkspacePorts.rows(found, of: workspaceID)
            trouble = nil
        case .failure(let failure):
            trouble = failure.sentence
        }
        hasRead = true
    }
}
