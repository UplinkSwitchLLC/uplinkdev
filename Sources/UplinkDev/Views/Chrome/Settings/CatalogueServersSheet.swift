import SwiftUI
import Core

struct CatalogueServersSheet: View {
    let model: CatalogueModel
    var workspace: Workspace?
    var onDone: () -> Void

    @State private var adding: CatalogueServer?

    init(model: CatalogueModel, workspace: Workspace?, adding: CatalogueServer? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.workspace = workspace
        self.onDone = onDone
        _adding = State(initialValue: adding)
    }

    var body: some View {
        if let adding {
            CatalogueAddServerForm(model: model, server: adding, workspace: workspace) {
                self.adding = nil
            } onAdded: {
                self.adding = nil
            }
        } else {
            list
        }
    }

    private var list: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            HStack(spacing: Metrics.spacing) {
                TextField("Search", text: $model.search, prompt: Text(CatalogueWording.searchServers))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                Picker("Category", selection: $model.category) {
                    Text(CatalogueWording.everyCategory).tag(CatalogueCategory?.none)
                    ForEach(CatalogueCategory.allCases, id: \.self) { category in
                        Text(category.label).tag(CatalogueCategory?.some(category))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .padding(Metrics.gutter)

            Form {
                Section {
                    let shown = model.servers
                    if shown.isEmpty {
                        Text(CatalogueWording.nothingMatches).settingsFootnote()
                    } else {
                        ForEach(shown) { server in
                            row(server)
                        }
                    }
                } header: {
                    Text(CatalogueWording.serversTitle)
                } footer: {
                    Text(CatalogueWording.serversFooter).settingsFootnote()
                }
            }
            .settingsForm()

            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 640, height: 640)
    }

    private func row(_ server: CatalogueServer) -> some View {
        HStack(alignment: .top, spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                HStack(spacing: Metrics.spacing) {
                    Text(server.name).lineLimit(1)
                    Text(MCPHubWording.shortTransport(server.launch.kind))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                    Text(server.category.label)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                Text(server.purpose)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(server.launch.shown)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let note = server.note {
                    Text(note).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Metrics.spacing)
            if model.isAdded(server) {
                Text(CatalogueWording.added).font(Typo.caption).foregroundStyle(Palette.positive)
            } else {
                Button(CatalogueWording.add) { adding = server }
                    .accessibilityLabel("Add \(server.name)")
            }
        }
        .padding(.vertical, Metrics.spacingTight)
    }
}
