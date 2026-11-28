import Core
import SwiftUI

struct AgentModelFetchSection: View {
    let kind: AgentKind

    @Environment(AppModel.self) private var app
    @State private var remembered = 0
    @State private var isFetching = false
    @State private var failure: String?

    var body: some View {
        Section {
            HStack(spacing: Metrics.gutter) {
                Button("Fetch Models") { Task { await fetch() } }
                    .disabled(isFetching)
                if isFetching { ProgressView().controlSize(.small) }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.negative)
                        .lineLimit(3)
                }
                Spacer()
            }
        } header: {
            Text("Models")
        } footer: {
            Text(AgentModelMemory.sentence(for: kind, remembered: remembered))
                .settingsFootnote()
        }
        .task(id: kind) {
            remembered = await AgentModelMemory.load(kind, from: app.store).count
        }
    }

    private func fetch() async {
        isFetching = true
        failure = nil
        defer { isFetching = false }
        do {
            let models = try await AgentModelSource.fetchNow(kind, store: app.store, gateway: GatewayModel.shared.service)
            remembered = models.count
            ComposerModelCatalog.shared.refresh()
        } catch {
            failure = error.readableMessage
        }
    }
}
