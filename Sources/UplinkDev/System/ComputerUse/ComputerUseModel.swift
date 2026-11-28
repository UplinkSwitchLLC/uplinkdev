import Foundation
import Observation
import Core

struct ComputerUseSheetRequest: Identifiable, Equatable {
    let workspace: Workspace

    var id: WorkspaceID { workspace.id }
}

@MainActor
@Observable
final class ComputerUseModel {
    static let shared = ComputerUseModel()

    @ObservationIgnored let control = ComputerUseControl()

    private(set) var on: [Workspace] = []
    private(set) var running: Set<WorkspaceID> = []
    var sheet: ComputerUseSheetRequest?

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private let hotKey = ComputerUseHotKey()
    @ObservationIgnored private var watching: Task<Void, Never>?

    private init() {}

    static let drive: ComputerUseCommanding = { command, _ in
        await ComputerUseDesk.live.perform(command) { await ComputerUseModel.shared.control.isTripped }
    }

    func isOn(_ workspace: WorkspaceID) -> Bool {
        on.contains { $0.id == workspace }
    }

    func open(_ workspace: Workspace) {
        sheet = ComputerUseSheetRequest(workspace: workspace)
    }

    func start(_ app: AppModel) async {
        guard watching == nil, let store = app.store else { return }
        self.app = app
        hotKey.onPress = { [weak self] in
            Task { await self?.stopEverywhere() }
        }
        let control = control
        watching = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await _ in store.changes(of: [.settings, .workspaces]) {
                        await self?.refresh()
                    }
                }
                group.addTask {
                    for await _ in await control.changes() {
                        await self?.refreshRunning()
                    }
                }
            }
        }
        await refresh()
    }

    func refresh() async {
        guard let store = app?.store else { return }
        let stored = await ComputerUseSwitch.workspacesOn(in: store)
        let tripped = await control.isTripped
        let now = tripped ? [] : stored
        guard now != on else { return }
        on = now
        hotKey.setRegistered(!on.isEmpty)
        ComputerUseStatusItem.shared.show(on, running: running)
    }

    private func refreshRunning() async {
        let now = await control.runningWorkspaces
        guard now != running else { return }
        running = now
        ComputerUseStatusItem.shared.show(on, running: running)
    }

    func turnOff(_ workspace: WorkspaceID) async {
        guard let store = app?.store else { return }
        if await !ComputerUseSwitch.turnOff([workspace], in: store).isEmpty {
            app?.notice = Notice(message: ComputerUseWording.turnOffFailure, tone: .error)
        }
        await refresh()
    }

    func stopEverywhere() async {
        await control.trip()
        on = []
        hotKey.setRegistered(false)
        ComputerUseStatusItem.shared.show([], running: [])
        guard let store = app?.store else { return }
        let outcome = await ComputerUseSwitch.turnEveryOneOff(in: store)
        app?.notice = Notice(
            message: outcome.failed ? ComputerUseWording.stopFailure : ComputerUseWording.stoppedNotice(outcome.turnedOff),
            tone: .warning
        )
        await refresh()
    }
}
