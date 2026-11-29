import SwiftUI
import Core

struct MCPServerEditing: Identifiable {
    let id = UUID()
    var draft: MCPServerDraft
    var rows: [EnvironmentRow]
}

struct MCPSettingsView: View {
    @Environment(AppModel.self) private var app

    @State private var editing: MCPServerEditing?
    @State private var isImporting = false

    private var model: MCPHubModel { .shared }
    private var catalogue: CatalogueModel { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if let failure = model.saveFailure {
                ErrorBanner(title: MCPHubWording.pageTitle, message: failure) {
                    model.dismissSaveFailure()
                }
                .padding(Metrics.inset)
            }
            Form {
                Section {
                    if model.servers.isEmpty {
                        Text(MCPHubWording.emptyList).settingsFootnote()
                    } else {
                        ForEach(model.servers) { server in
                            row(server)
                        }
                    }
                    HStack(spacing: Metrics.spacing) {
                        Button(MCPHubWording.addServer) {
                            editing = MCPServerEditing(draft: .blank, rows: [])
                        }
                        Button(MCPHubWording.importServers) { isImporting = true }
                        Button(CatalogueWording.browseServers) { catalogue.isBrowsingServers = true }
                    }
                    .disabled(!model.isLoaded)
                } header: {
                    Text(MCPHubWording.sectionTitle)
                } footer: {
                    Text(MCPHubWording.sectionFooter).settingsFootnote()
                }
            }
            .settingsForm()
        }
        .task {
            if let store = app.store { await model.reload(from: store) }
        }
        .sheet(item: $editing) { editing in
            MCPServerEditor(editing: editing, model: model) { draft, rows in
                model.commit(draft, rows: rows)
                self.editing = nil
            } onCancel: {
                self.editing = nil
            }
        }
        .sheet(isPresented: Binding(get: { catalogue.isBrowsingServers }, set: { catalogue.isBrowsingServers = $0 })) {
            CatalogueServersSheet(model: catalogue, workspace: app.selectedWorkspace) {
                catalogue.isBrowsingServers = false
            }
        }
        .sheet(isPresented: $isImporting) {
            MCPImportSheet(model: model, projects: app.repos.map(\.path)) {
                isImporting = false
            }
        }
    }

    private func row(_ server: MCPServerDefinition) -> some View {
        HStack(alignment: .top, spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                HStack(spacing: Metrics.spacing) {
                    Text(server.name).lineLimit(1)
                    Text(MCPHubWording.shortTransport(server.transport.kind))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                Text(server.transport.target)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let skips = model.skips(for: server) {
                    Text(skips)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Metrics.spacing)
            Toggle("Enabled", isOn: Binding(
                get: { server.isEnabled },
                set: { model.setEnabled(server, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("Use \(server.name) in every workspace")
            Button("Edit\u{2026}") {
                editing = MCPServerEditing(draft: MCPServerDraft(server: server), rows: MCPHubModel.rows(of: server))
            }
            Button("Delete", role: .destructive) { model.delete(server) }
        }
        .padding(.vertical, Metrics.spacingTight)
    }
}
