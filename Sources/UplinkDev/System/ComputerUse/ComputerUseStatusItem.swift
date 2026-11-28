import AppKit
import SwiftUI
import Core

@MainActor
final class ComputerUseStatusItem: NSObject {
    static let shared = ComputerUseStatusItem()

    private var item: NSStatusItem?
    private var hosting: NSHostingView<ComputerUseStatusMark>?
    private var workspaces: [Workspace] = []

    private static let width: CGFloat = 34

    func show(_ workspaces: [Workspace], running: Set<WorkspaceID>) {
        self.workspaces = workspaces
        guard !workspaces.isEmpty else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            hosting = nil
            return
        }
        let item = item ?? makeItem()
        let mark = ComputerUseStatusMark(isRunning: !running.isDisjoint(with: workspaces.map(\.id)))
        hosting?.rootView = mark
        let title = ComputerUseWording.statusItem(workspaces.map(\.name))
        item.button?.toolTip = title
        item.button?.setAccessibilityLabel(title)
        item.menu = menu(title: title)
    }

    private func makeItem() -> NSStatusItem {
        let created = NSStatusBar.system.statusItem(withLength: Self.width)
        let view = NSHostingView(rootView: ComputerUseStatusMark(isRunning: false))
        view.frame = NSRect(x: 0, y: 0, width: Self.width, height: NSStatusBar.system.thickness)
        created.button?.addSubview(view)
        hosting = view
        item = created
        return created
    }

    private func menu(title: String) -> NSMenu {
        let menu = NSMenu()
        let heading = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        menu.addItem(.separator())
        for (index, workspace) in workspaces.enumerated() {
            let turnOff = NSMenuItem(
                title: "\(ComputerUseWording.turnOffTitle) for \(workspace.name)",
                action: #selector(turnOff(_:)), keyEquivalent: ""
            )
            turnOff.target = self
            turnOff.tag = index
            menu.addItem(turnOff)
        }
        menu.addItem(.separator())
        let stop = NSMenuItem(title: ComputerUseWording.stopTitle, action: #selector(stop), keyEquivalent: "\u{1b}")
        stop.keyEquivalentModifierMask = .command
        stop.target = self
        menu.addItem(stop)
        return menu
    }

    @objc private func turnOff(_ sender: NSMenuItem) {
        guard workspaces.indices.contains(sender.tag) else { return }
        let workspace = workspaces[sender.tag].id
        Task { await ComputerUseModel.shared.turnOff(workspace) }
    }

    @objc private func stop() {
        Task { await ComputerUseModel.shared.stopEverywhere() }
    }
}

struct ComputerUseStatusMark: View {
    var isRunning: Bool

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "cursorarrow.rays")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.warning)
            PulsingDot(diameter: 6, tint: Palette.warning, isMoving: isRunning)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}
