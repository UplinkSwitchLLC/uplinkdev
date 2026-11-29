import SwiftUI
import Core

struct JiraSiteSettingsSection: View {
    @Environment(AppModel.self) private var app

    @State private var site = ""
    @State private var failure: String?
    @State private var isLoaded = false

    var body: some View {
        Section {
            LabeledContent("Jira site") {
                TextField("Jira site", text: $site, prompt: Text("yourteam.atlassian.net"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .onSubmit(save)
                    .disabled(!isLoaded)
            }
        } header: {
            Text("Issue links")
        } footer: {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                Text("A key such as KAN-641, pasted into a workspace's links or read from its branch name, opens on this site. Leave it blank to keep keys without a link.")
                    .settingsFootnote()
                if let failure {
                    Text(failure)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.negative)
                }
            }
        }
        .task {
            guard let store = app.store else { return }
            site = await WorkspaceReferenceSite.load(from: store) ?? ""
            isLoaded = true
        }
        .onDisappear(perform: save)
    }

    private func save() {
        guard isLoaded, let store = app.store else { return }
        let text = site
        Task {
            do {
                try await WorkspaceLinksModel.shared.saveJiraSite(text, to: store)
                failure = nil
                site = await WorkspaceReferenceSite.load(from: store) ?? ""
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
