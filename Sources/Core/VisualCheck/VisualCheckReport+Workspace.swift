import Foundation

extension VisualCheckShelf {
    public func report(for workspace: Workspace, store: Store) async -> String? {
        let kept = VisualCheckViewing.newestFirst(await checks(in: workspace, store: store))
        guard !kept.isEmpty else { return nil }
        let forge = await VisualCheckForge.of(worktree: workspace.path)
        let entries = kept.map { VisualCheckReportEntry.kept($0, comparison: compare($0, worktree: workspace.path)) }
        return VisualCheckReport.markdown(for: entries, on: forge)
    }
}
