import SwiftUI
import Core

struct CustomAgentsSection: View {
    @Environment(AppModel.self) private var app

    @State private var model = CustomAgentsModel()
    @State private var editing: CustomAgentDraft?

    var body: some View {
        Section {
            if let failure = model.saveFailure {
                ErrorBanner(title: "Custom agents", message: failure) {
                    model.dismissSaveFailure()
                }
            }
            if model.agents.isEmpty {
                Text(CustomAgentWording.emptyList).settingsFootnote()
            } else {
                ForEach(model.agents) { agent in
                    row(agent)
                }
            }
            Button(CustomAgentWording.addAgent) {
                editing = CustomAgentDraft(agent: CustomAgent(name: "", executable: ""))
            }
            .disabled(!model.isLoaded)
        } header: {
            Text(CustomAgentWording.sectionTitle)
        } footer: {
            Text(CustomAgentWording.sectionFooter).settingsFootnote()
        }
        .task { await model.load(from: app.store) }
        .sheet(item: $editing) { draft in
            CustomAgentEditor(draft: draft, model: model) { agent, rows in
                model.commit(agent, rows: rows, in: app.store)
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }

    private func row(_ agent: CustomAgent) -> some View {
        HStack(spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text(agent.name).lineLimit(1)
                Text(agent.executable)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Metrics.spacing)
            Text(model.status(of: agent))
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
            Button("Edit\u{2026}") { editing = CustomAgentDraft(agent: agent) }
            Button("Delete", role: .destructive) { model.delete(agent, in: app.store) }
        }
        .padding(.vertical, Metrics.spacingTight)
    }
}
