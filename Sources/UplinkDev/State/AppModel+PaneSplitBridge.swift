import Core

extension AppModel {
    func splitPaneForBridge(
        _ order: PaneOrder, axis: SplitAxis, anchor: PaneSplitAnchor, in workspaceID: WorkspaceID
    ) async -> PaneOutcome {
        guard let model = paneTarget(workspaceID) else { return .refused(Self.noWorkspaceForPane) }
        let tabs = WorkspaceTabsStore.shared
        let entries = tabs.entries(in: model)
        guard let destination = anchor.resolve(
            in: paneSplitSnapshots(of: entries), selected: tabs.selectedTab(in: model, entries: entries)
        ) else {
            return .refused(
                anchor == .activePane
                    ? "There is no selected pane to split. Nothing was opened."
                    : "The chat making this request is not open in a tab. Nothing was opened."
            )
        }
        let original = tabs.content(of: destination.pane, in: destination.tab)

        let content: PaneContent
        if order.kind == .chat {
            guard let session = await model.createSession(title: order.title) else {
                return .refused("UplinkDev could not create the new chat. Nothing was split.")
            }
            content = .chat(session.id)
        } else {
            var opened: PaneContent?
            NewPane.open(order.kind, in: model, url: order.url ?? "", title: order.title, browserAccess: .agents) { opened = $0 }
            guard let opened else { return .refused("UplinkDev could not create the new pane. Nothing was split.") }
            content = opened
        }

        guard paneTarget(workspaceID) === model,
              tabs.entries(in: model).contains(destination.tab),
              tabs.layout(of: destination.tab).contains(destination.pane),
              tabs.content(of: destination.pane, in: destination.tab) == original,
              tabs.split(tab: destination.tab, pane: destination.pane, axis: axis, showing: content) != nil else {
            return .refused("The target pane changed before it could be split. The new content is available as a separate tab.")
        }
        tabs.select(destination.tab, in: model)
        let placement = axis == .horizontal ? "to the right of" : "below"
        let target = anchor == .activePane ? "the selected pane" : "the chat making this request"
        return .opened("Opened a new \(order.kind.title) pane \(placement) \(target), inside the same tab.")
    }

    func paneSplitSnapshots(of entries: [PaneContent]) -> [PaneSplitAnchor.Tab] {
        let tabs = WorkspaceTabsStore.shared
        return entries.map { tab in
            let layout = tabs.layout(of: tab)
            return PaneSplitAnchor.Tab(
                root: tab, layout: layout,
                contents: Dictionary(uniqueKeysWithValues: layout.panes.map {
                    ($0, tabs.content(of: $0, in: tab))
                })
            )
        }
    }
}
