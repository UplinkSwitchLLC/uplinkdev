import Foundation
import Observation
import Core

struct WorkspaceLinksSheetRequest: Identifiable, Equatable {
    let workspace: Workspace

    var id: WorkspaceID { workspace.id }
}

@MainActor
@Observable
final class WorkspaceLinksModel {
    static let shared = WorkspaceLinksModel()

    var sheet: WorkspaceLinksSheetRequest?
    private(set) var stored: [WorkspaceID: [WorkspaceReference]] = [:]
    private(set) var jiraSite: String?
    var notice: String?

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var watching: Task<Void, Never>?

    private init() {}

    func open(_ workspace: Workspace) {
        notice = nil
        sheet = WorkspaceLinksSheetRequest(workspace: workspace)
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
        let all = await WorkspaceReferenceBook.all(in: store)
        let site = await WorkspaceReferenceSite.load(from: store)
        if all != stored { stored = all }
        if site != jiraSite { jiraSite = site }
    }

    func references(for workspace: Workspace) -> [WorkspaceReference] {
        WorkspaceReferenceBook.references(for: workspace, stored: stored[workspace.id] ?? [], jiraSite: jiraSite)
    }

    func firstJiraKey(for workspace: Workspace) -> String? {
        references(for: workspace).lazy.compactMap(\.jiraKey).first
    }

    @discardableResult
    func add(_ text: String, to workspace: Workspace) async -> Bool {
        guard let store = app?.store else { return false }
        var context = WorkspaceReferenceContext(jiraSite: jiraSite)
        if WorkspaceReferenceParser.isNumberShaped(text), let repo = app?.repos.first(where: { $0.id == workspace.repoID }) {
            context.forge = await Forge.repository(forDirectory: repo.path)
        }
        switch WorkspaceReferenceParser.parse(text, context: context) {
        case .failure(let refusal):
            notice = refusal.sentence
            return false
        case .success(let reference):
            do {
                let outcome = try await WorkspaceReferenceBook.add(reference, to: workspace.id, by: .owner, in: store)
                notice = outcome.sentence
                await refresh()
                if case .added = outcome { return true }
                return false
            } catch {
                notice = "UplinkDev could not save that link: \(error.localizedDescription)"
                return false
            }
        }
    }

    func remove(_ reference: WorkspaceReference, from workspace: Workspace) async {
        guard let store = app?.store else { return }
        do {
            notice = try await WorkspaceReferenceBook.remove(reference, from: workspace, in: store).sentence
            await refresh()
        } catch {
            notice = "UplinkDev could not remove that link: \(error.localizedDescription)"
        }
    }

    func saveJiraSite(_ text: String, to store: Store) async throws {
        jiraSite = try await WorkspaceReferenceSite.save(text, to: store)
    }

    #if DEBUG
    func seed(_ stored: [WorkspaceID: [WorkspaceReference]], jiraSite: String?) {
        self.stored = stored
        self.jiraSite = jiraSite
    }
    #endif
}
