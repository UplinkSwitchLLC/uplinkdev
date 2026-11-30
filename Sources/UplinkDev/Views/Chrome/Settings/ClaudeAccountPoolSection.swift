import SwiftUI
import Core

struct ClaudeAccountsBlock: View {
    @Environment(AppModel.self) private var app

    let accounts: AgentAccountPanel
    let activity: AgentAccountsModel.Activity
    var removalNotice: AgentAccountRemovalNotice?
    var onDismissRemovalNotice: () -> Void = {}
    let canSignIn: Bool
    let onAdd: () -> Void
    let onRemove: (AgentAccountPanel.Row) -> Void
    let onSignInAgain: (AgentAccountPanel.Row) -> Void

    private var model: ClaudeAccountPoolModel { app.claudeAccountPool }

    var body: some View {
        AgentAccountsSection(
            panel: accounts,
            activity: activity,
            removalNotice: removalNotice,
            onDismissRemovalNotice: onDismissRemovalNotice,
            canSignIn: canSignIn,
            onAdd: onAdd,
            onRemove: onRemove,
            onSignInAgain: onSignInAgain,
            poolAt: { panel(at: $0) }
        ) { account, isMember in
            Task { await model.setMember(account, isMember, of: panel(at: .now).holder, store: app.store) }
        }
        ClaudeAccountPoolSection(panel: panel(at: .now), failure: model.failure) { isOn in
            Task { await model.setAutoPick(isOn, store: app.store) }
        } onRotation: { rotation in
            Task { await model.setRotation(rotation, store: app.store) }
        }
    }

    private func panel(at now: Date) -> ClaudeAccountPoolPanel {
        model.panel(
            in: app.activeProfileID, book: app.agentAccounts.book, standings: app.agentAccounts.standings, at: now
        )
    }
}

struct ClaudeAccountPoolSection: View {
    let panel: ClaudeAccountPoolPanel
    let failure: String?
    let onAutoPick: (Bool) -> Void
    let onRotation: (ClaudeAccountPool.Rotation) -> Void

    var body: some View {
        Section {
            Toggle(ClaudeAccountPoolPanel.autoPickTitle, isOn: Binding(get: { panel.autoPick }, set: { onAutoPick($0) }))

            Picker(ClaudeAccountPoolPanel.rotationTitle, selection: Binding(get: { panel.rotation }, set: { onRotation($0) })) {
                ForEach(ClaudeAccountPool.Rotation.allCases) { rotation in
                    Text(rotation.title).tag(rotation)
                }
            }
            .pickerStyle(.menu)

            if let failure {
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
