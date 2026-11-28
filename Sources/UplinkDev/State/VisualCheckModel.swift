import AppKit
import Core
import Foundation
import Observation

struct VisualCheckViewerRequest: Identifiable, Equatable {
    let check: VisualCheck
    let worktree: String
    let comparison: VisualCheckComparison?
    let opening: VisualCheckViewing

    var id: VisualCheckID { check.id }
}

struct VisualCheckRowState: Identifiable, Equatable {
    let check: VisualCheck
    let comparison: VisualCheckComparison?

    var id: VisualCheckID { check.id }
}

@MainActor
@Observable
final class VisualCheckModel {
    static let shared = VisualCheckModel()

    @ObservationIgnored let shelf = VisualCheckShelf()

    private(set) var checks: [WorkspaceID: [VisualCheck]] = [:]
    private(set) var comparisons: [VisualCheckID: VisualCheckComparison] = [:]
    private(set) var forges: [WorkspaceID: VisualCheckForge] = [:]
    private(set) var busy: Set<VisualCheckID> = []
    private(set) var uploading: Set<WorkspaceID> = []
    var viewer: VisualCheckViewerRequest?

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var compared: [VisualCheckID: String] = [:]

    private init() {}

    func hasChecks(_ workspace: WorkspaceID) -> Bool {
        !(checks[workspace] ?? []).isEmpty
    }

    func rows(for workspace: WorkspaceID) -> [VisualCheckRowState] {
        VisualCheckViewing.newestFirst(checks[workspace] ?? []).map {
            VisualCheckRowState(check: $0, comparison: comparisons[$0.id])
        }
    }

    func start(_ app: AppModel) async {
        guard watching == nil, let store = app.store else { return }
        self.app = app
        watching = Task { [weak self] in
            for await _ in store.changes(of: [.settings, .workspaces]) {
                await self?.refreshAll()
            }
        }
        await refreshAll()
    }

    func refreshAll() async {
        guard let app else { return }
        for workspace in app.workspaces { await refresh(workspace) }
    }

    func refresh(_ workspace: Workspace) async {
        guard let store = app?.store else { return }
        let found = await shelf.checks(in: workspace, store: store)
        if found != checks[workspace.id] ?? [] { checks[workspace.id] = found.isEmpty ? nil : found }
        for check in found {
            let key = Self.comparisonKey(check)
            guard compared[check.id] != key else { continue }
            compared[check.id] = key
            comparisons[check.id] = await shelf.compare(check, worktree: workspace.path)
        }
        if !found.isEmpty, forges[workspace.id] == nil {
            forges[workspace.id] = await VisualCheckForge.of(worktree: workspace.path)
        }
    }

    func open(_ check: VisualCheck, in workspace: Workspace, at viewing: VisualCheckViewing) {
        let comparison = comparisons[check.id]
        let available = VisualCheckViewing.available(for: check, comparison: comparison)
        guard let opening = VisualCheckViewing.opening(viewing, among: available) else { return }
        viewer = VisualCheckViewerRequest(check: check, worktree: workspace.path, comparison: comparison, opening: opening)
    }

    func capture(_ check: VisualCheck, phase: VisualCheckPhase, in workspace: Workspace) async {
        guard let app, !busy.contains(check.id) else { return }
        busy.insert(check.id)
        defer { busy.remove(check.id) }
        if let refusal = await app.captureVisualCheckForOwner(check, phase: phase, in: workspace) {
            app.notice = Notice(message: refusal, tone: .warning)
        }
        await refresh(workspace)
    }

    func delete(_ check: VisualCheck, in workspace: Workspace) async {
        guard let store = app?.store else { return }
        do {
            try await shelf.delete(check.id, in: workspace, store: store)
        } catch {
            app?.notice = Notice(message: "The check could not be deleted: \(error.localizedDescription)", tone: .error)
        }
        comparisons[check.id] = nil
        compared[check.id] = nil
        await refresh(workspace)
    }

    func copyReport(for workspace: Workspace) {
        let entries = rows(for: workspace.id).map { row in
            VisualCheckReportEntry.kept(row.check, comparison: row.comparison ?? VisualCheckComparison(verdict: .missing([])))
        }
        copy(VisualCheckReport.markdown(for: entries, on: forges[workspace.id] ?? .other))
        app?.notice = Notice(message: "Copied the visual check report.")
    }

    func attach(for workspace: Workspace) async {
        guard let forge = forges[workspace.id], forge.uploadsPictures, !uploading.contains(workspace.id) else { return }
        uploading.insert(workspace.id)
        defer { uploading.remove(workspace.id) }
        let rows = rows(for: workspace.id)
        var wanted: [(VisualCheckID, VisualCheckPicture, String)] = []
        for row in rows {
            for (picture, path) in Self.paths(of: row, worktree: workspace.path) { wanted.append((row.id, picture, path)) }
        }
        switch await VisualCheckUpload.upload(wanted.map(\.2), to: forge, in: workspace.path) {
        case .failure(let refusal):
            app?.notice = Notice(message: refusal.sentence, tone: .error)
        case .success(let uploaded):
            let entries = rows.map { row in
                var links: [VisualCheckPicture: String] = [:]
                for (id, picture, path) in wanted where id == row.id { links[picture] = uploaded[path] }
                return VisualCheckReportEntry.kept(row.check, comparison: row.comparison ?? VisualCheckComparison(verdict: .missing([])))
                    .uploading(links)
            }
            copy(VisualCheckReport.markdown(for: entries, on: forge))
            app?.notice = Notice(
                message: "Uploaded \(uploaded.count) pictures to GitLab and copied the report for the "
                    + "\(forge.pullRequestNoun) description."
            )
        }
    }

    func uploadCount(for workspace: Workspace) -> Int {
        rows(for: workspace.id).reduce(0) { $0 + Self.paths(of: $1, worktree: workspace.path).count }
    }

    private static func paths(of row: VisualCheckRowState, worktree: String) -> [(VisualCheckPicture, String)] {
        var paths: [(VisualCheckPicture, String)] = []
        if let before = row.check.before { paths.append((.before, VisualCheckShelf.path(of: before.file, worktree: worktree))) }
        if let after = row.check.after { paths.append((.after, VisualCheckShelf.path(of: after.file, worktree: worktree))) }
        if let diff = row.comparison?.diffPath { paths.append((.diff, diff)) }
        return paths
    }

    private static func comparisonKey(_ check: VisualCheck) -> String {
        "\(check.before?.file ?? "-")|\(check.after?.file ?? "-")"
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
