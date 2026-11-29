import SwiftUI
import Core

struct IdleArchiveSettingsSection: View {
    @Environment(AppModel.self) private var app

    @State private var policy = IdleArchive()
    @State private var wouldArchive: [String]?
    @State private var isLoaded = false
    @State private var isRunning = false
    @State private var answer: AppAlert?

    var body: some View {
        IdleArchiveFields(
            policy: binding, wouldArchive: wouldArchive, isEnabled: isLoaded, isRunning: isRunning
        ) { run() }
        .task(id: app.archivedRevision) {
            guard let store = app.store else { return }
            if !isLoaded {
                policy = await IdleArchive.load(from: store)
                isLoaded = true
            }
            await refresh()
        }
        .alert(item: $answer) { shown in
            Alert(title: Text(shown.title), message: Text(shown.message))
        }
    }

    private func refresh() async {
        guard policy.isEnabled else {
            wouldArchive = nil
            return
        }
        wouldArchive = await app.idleArchivePreview(under: policy)
            .filter { $0.verdict == .archive }
            .map(\.workspace.name)
    }

    private func run() {
        isRunning = true
        Task {
            let sweep = await app.archiveIdleWorkspaces()
            isRunning = false
            answer = AppAlert(
                title: "Idle workspaces",
                message: sweep.notice ?? (sweep.refused.isEmpty ? "Nothing was idle enough to archive." : sweep.refused.joined(separator: "\n"))
            )
            await refresh()
        }
    }

    private var binding: Binding<IdleArchive> {
        Binding(
            get: { policy },
            set: { chosen in
                policy = chosen
                guard let store = app.store else { return }
                Task {
                    do {
                        try await chosen.save(to: store)
                    } catch {
                        app.notice = Notice(
                            message: "The idle archive setting was not saved. \(error.readableMessage)", tone: .warning
                        )
                        policy = await IdleArchive.load(from: store)
                    }
                    await refresh()
                }
            }
        )
    }
}

struct IdleArchiveFields: View {
    @Binding var policy: IdleArchive
    let wouldArchive: [String]?
    let isEnabled: Bool
    let isRunning: Bool
    let onRun: () -> Void

    var body: some View {
        Section {
            Picker("Archive when idle for", selection: $policy.days) {
                Text("Never").tag(Int?.none)
                ForEach(IdleArchive.offeredDays, id: \.self) { days in
                    Text(IdleArchive.daysLabel(days)).tag(Int?.some(days))
                }
            }
            .disabled(!isEnabled)

            if policy.isEnabled {
                SettingsRow("Archive idle workspaces now") {
                    Button("Archive Now") { onRun() }
                        .disabled(isRunning || (wouldArchive ?? []).isEmpty)
                }
            }
        } header: {
            Text("Idle workspaces")
        } footer: {
            Text(IdleArchive.footer(wouldArchive: policy.isEnabled ? wouldArchive : nil))
                .settingsFootnote()
        }
    }
}
