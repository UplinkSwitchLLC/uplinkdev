import SwiftUI
import Core

struct CenterColumnView: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
        CenterPanesView(model: model)
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                WorkspaceBranchNotice(workspaceID: model.workspace.id)
                WorkspaceSettingsNotices(model: model)
                ComputerUseBanner(workspace: model.workspace)
            }
        }
        .task(id: model.workspace.id) {
            openStartingPane()
            await model.onAppear()
            WorkspaceTabsStore.shared.reconcile(in: model)
            await RunScriptLauncher.shared.considerAutostart(in: model)
            await BrowserFaviconStore.shared.warm()
        }
        .onChange(of: model.settings.runScripts) { _, _ in
            Task { await RunScriptLauncher.shared.considerAutostart(in: model) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .uplinkdevRenameTab)) { _ in
            guard let selected = WorkspaceTabsStore.shared.selectedTab(in: model) else { return }
            TabRenameField.shared.state.begin(selected.id, in: model.workspace.id)
        }
        .onChange(of: model.workspace.id) { previous, _ in
            TabRenameField.shared.state.end(in: previous)
        }
        .onDisappear {
            TabRenameField.shared.state.end(in: model.workspace.id)
        }
    }

    private func openStartingPane() {
        let workspaceID = model.workspace.id
        CenterTabStore.shared.load(workspaceID: workspaceID)
        guard let opening = WorkspaceStartMode.consumeOpeningTab(workspaceID: workspaceID) else {
            return
        }
        guard opening.cliAgentKind == nil else { return }
        NewPane.open(opening.pane, in: model) { WorkspaceTabsStore.shared.select($0, in: model) }
    }
}
