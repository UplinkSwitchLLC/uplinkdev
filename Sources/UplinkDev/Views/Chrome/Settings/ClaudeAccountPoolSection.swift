import SwiftUI
import Core

struct ClaudeAccountPoolSection: View {
    @Environment(AppModel.self) private var app

    let canSignIn: Bool
    let onAdd: () -> Void

    private var model: ClaudeAccountPoolModel { app.claudeAccountPool }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(panel(at: context.date))
        }
        .task {
            await model.load(store: app.store)
            await model.refreshActivity(store: app.store)
        }
    }

    private func panel(at now: Date) -> ClaudeAccountPoolPanel {
        model.panel(
            in: app.activeProfileID, book: app.agentAccounts.book, standings: app.agentAccounts.standings, at: now
        )
    }

    private func content(_ panel: ClaudeAccountPoolPanel) -> some View {
        Section {
            ForEach(panel.rows) { row in
                Toggle(isOn: Binding(
                    get: { row.isMember },
                    set: { isMember in
                        Task { await model.setMember(row.id, isMember, of: panel.holder, store: app.store) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                        Text(row.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text([row.plan, row.status].compactMap(\.self).joined(separator: " · "))
                            .font(Typo.caption)
                            .foregroundStyle(row.isLimited ? Palette.warning : Palette.textSecondary)
                            .monospacedDigit()
                    }
                }
                .toggleStyle(.checkbox)
            }

            Button(ClaudeAccountPoolPanel.addTitle, action: onAdd)
                .disabled(!canSignIn)

            Toggle(ClaudeAccountPoolPanel.autoPickTitle, isOn: Binding(
                get: { panel.autoPick },
                set: { isOn in Task { await model.setAutoPick(isOn, store: app.store) } }
            ))

            Picker(ClaudeAccountPoolPanel.rotationTitle, selection: Binding(
                get: { panel.rotation },
                set: { rotation in Task { await model.setRotation(rotation, store: app.store) } }
            )) {
                ForEach(ClaudeAccountPool.Rotation.allCases) { rotation in
                    Text(rotation.title).tag(rotation)
                }
            }

            if let failure = model.failure {
                Text(failure)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(ClaudeAccountPoolPanel.title)
        } footer: {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                ForEach(panel.notes, id: \.self) { note in
                    Text(note).settingsFootnote()
                }
                Text(ClaudeAccountPoolPanel.footnote).settingsFootnote()
            }
        }
    }
}
