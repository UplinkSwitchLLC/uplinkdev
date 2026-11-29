import SwiftUI
import Core

struct FleetWindow: Scene {
    let model: AppModel

    static let id = "fleet"

    var body: some Scene {
        Window(FleetBriefing.title, id: Self.id) {
            FleetView()
                .environment(model)
                .windowRole(.reading)
        }
        .defaultSize(width: 920, height: 680)
        .defaultPosition(.center)
    }
}

struct FleetView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(SleepPrevention.settingKey) private var preventsSleep = SleepPrevention.isOnByDefault
    @AppStorage(KeepAwake.lidKey) private var lidEnabled = false

    private var fleet: FleetModel { FleetModel.shared }
    private var decisions: DecisionModel { DecisionModel.shared }

    var body: some View {
        FleetScreen(
            snapshot: fleet.snapshot,
            rows: fleet.rows,
            totals: fleet.totals,
            sinceLine: fleet.sinceLine,
            projects: fleet.projects,
            presets: fleet.presets,
            lidSentence: FleetBriefing.lidSentence(preventsSleep: preventsSleep, lidHeld: lidEnabled),
            decisions: FleetDecisions(cards: decisions.open, answering: decisions.answering, trouble: decisions.trouble),
            actions: actions,
            upcoming: AutomationModel.shared.tonight,
            part: Bindable(fleet).part
        )
        .onAppear { fleet.isShowing = true }
        .onDisappear { fleet.isShowing = false }
    }

    private var actions: FleetActions {
        FleetActions(
            open: { row in
                guard let id = row.workspaceID else { return }
                app.selection = .workspace(id)
            },
            review: { row in
                guard let id = row.workspaceID, let workspace = app.workspaces.first(where: { $0.id == id }) else { return }
                app.selection = .workspace(id)
                FileReview.toggle(in: app.model(for: workspace))
            },
            archive: { row in
                guard let id = row.workspaceID, let workspace = app.workspaces.first(where: { $0.id == id }) else { return }
                Task { _ = await app.archive(workspace, deleteBranch: false, allowsConfirmation: true) }
            },
            createPullRequest: { row, title, body in
                await fleet.openPullRequest(row, title: title, body: body)
            },
            visualChecks: { row in
                guard let id = row.workspaceID, let workspace = app.workspaces.first(where: { $0.id == id }),
                      let store = app.store
                else { return nil }
                return await VisualCheckModel.shared.shelf.report(for: workspace, store: store)
            },
            markSeen: { fleet.perform { await $0.markSeen() } },
            add: { task in await fleet.add(task) },
            cancel: { id in fleet.perform { _ = await $0.cancel(id) } },
            requeue: { id in fleet.perform { await $0.requeue(id) } },
            remove: { id in fleet.perform { await $0.remove(id) } },
            move: { id, offset in
                let index = fleet.snapshot.queue.tasks.firstIndex { $0.id == id } ?? 0
                fleet.perform { await $0.move(id, to: index + offset) }
            },
            update: { settings in fleet.perform { await $0.update(settings) } },
            resume: { fleet.perform { await $0.resume() } },
            answer: { id, option, text in decisions.answer(id, option: option, text: text) },
            openChat: { workspaceID, sessionID in Task { await app.openDecisionChat(workspaceID, sessionID) } }
        )
    }
}
