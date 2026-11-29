import Foundation
import Observation
import Core

struct WorkspaceCommentSheetRequest: Identifiable, Equatable {
    let workspace: Workspace

    var id: WorkspaceID { workspace.id }
}

@MainActor
@Observable
final class WorkspaceCommentsModel {
    static let shared = WorkspaceCommentsModel()

    var sheet: WorkspaceCommentSheetRequest?
    private(set) var stored: [WorkspaceID: WorkspaceComment] = [:]

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var watching: Task<Void, Never>?

    private init() {}

    func open(_ workspace: Workspace) {
        sheet = WorkspaceCommentSheetRequest(workspace: workspace)
    }

    func start(_ app: AppModel) async {
        guard watching == nil, let store = app.store else { return }
        self.app = app
        watching = Task { [weak self] in
            for await _ in store.changes(of: [.settings, .workspaces]) {
                await self?.refresh()
            }
        }
        await refresh()
    }

    func refresh() async {
        guard let store = app?.store else { return }
        let all = await WorkspaceCommentBook.all(in: store)
        if all != stored { stored = all }
    }

    func comment(for id: WorkspaceID) -> WorkspaceComment? {
        stored[id]
    }

    func save(_ text: String, for workspace: Workspace) async -> String? {
        guard let store = app?.store else { return "UplinkDev is still starting up." }
        do {
            try await WorkspaceCommentBook.set(text, for: workspace.id, by: .owner, in: store)
            await refresh()
            return nil
        } catch {
            return "The comment was not saved. \(error.readableMessage)"
        }
    }
}
