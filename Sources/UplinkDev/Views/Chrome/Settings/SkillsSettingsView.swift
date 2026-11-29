import SwiftUI
import Core

struct SkillsSettingsView: View {
    @Environment(AppModel.self) private var app

    var loads = true

    @State private var harness: AgentKind?
    @State private var search = ""
    @State private var detail: SkillLibraryRow?
    @State private var isImporting = false
    @State private var importLink = ""

    private var catalogue: CatalogueModel { .shared }

    private var model: SkillLibraryModel { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if let failure = model.failure {
                ErrorBanner(title: SkillsWording.pageTitle, message: failure) { model.dismissFailure() }
                    .padding(Metrics.inset)
            }
            Form {
                Section {
                    HStack(spacing: Metrics.spacing) {
                        TextField("Search", text: $search, prompt: Text(SkillsWording.searchPrompt))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                        Picker("Harness", selection: $harness) {
                            Text(SkillsWording.allHarnesses).tag(AgentKind?.none)
                            ForEach(SkillLibrary.harnesses(in: model.rows)) { kind in
                                Text(kind.label).tag(AgentKind?.some(kind))
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    let shown = SkillLibrary.matching(model.rows, harness: harness, search: search)
                    if !model.isLoaded {
                        ProgressView().controlSize(.small)
                    } else if shown.isEmpty {
                        Text(SkillsWording.emptyLibrary).settingsFootnote()
                    } else {
                        ForEach(shown) { row in
                            Button { detail = row } label: { libraryRow(row) }
                                .buttonStyle(.plain)
                        }
                    }
                    HStack(spacing: Metrics.spacing) {
                        Button(SkillsWording.importButton) {
                            importLink = ""
                            isImporting = true
                        }
                        Button(CatalogueWording.browsePlugins) { catalogue.isBrowsingPlugins = true }
                    }
                    .disabled(!model.isLoaded)
                } header: {
                    Text(SkillsWording.libraryTitle)
                } footer: {
                    Text(SkillsWording.libraryFooter).settingsFootnote()
                }

                if !model.manifest.records.isEmpty {
                    Section {
                        ForEach(model.manifest.records) { record in
                            importedRow(record)
                        }
                    } header: {
                        Text(SkillsWording.importedTitle)
                    } footer: {
                        Text(SkillsWording.importedFooter).settingsFootnote()
                    }
                }
            }
            .settingsForm()
        }
        .task {
            guard loads else { return }
            await model.load(from: app.store, project: app.selectedWorkspace?.path)
        }
        .sheet(item: $detail) { row in
            SkillDetailSheet(row: row, documentation: model.documentation(of: row)) { detail = nil }
        }
        .sheet(isPresented: Binding(get: { catalogue.isBrowsingPlugins }, set: { catalogue.isBrowsingPlugins = $0 })) {
            CataloguePluginsSheet(model: catalogue) { plugin in
                catalogue.isBrowsingPlugins = false
                importLink = plugin.link
                isImporting = true
            } onDone: {
                catalogue.isBrowsingPlugins = false
            }
        }
        .sheet(isPresented: $isImporting) {
            PluginImportSheet(model: model, link: importLink, fetchesAtOnce: !importLink.isEmpty) {
                model.closeImport()
                isImporting = false
            }
        }
    }

    private func importedRow(_ record: SkillImportRecord) -> some View {
        HStack(alignment: .top, spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text(record.name).lineLimit(1)
                Text(record.source)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(SkillsWording.summary(record))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                if let plugin = record.claudePlugin {
                    Text(SkillsWording.uninstallCommand(plugin))
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.textSecondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: Metrics.spacing)
            Menu(SkillsWording.uninstall) {
                Button(SkillsWording.removeShared) { Task { await model.uninstall(record, alsoFromClaude: false) } }
                if record.claudePlugin != nil {
                    Button(SkillsWording.removeEverywhere) { Task { await model.uninstall(record, alsoFromClaude: true) } }
                }
            }
            .fixedSize()
            .disabled(model.uninstalling.contains(record.key))
        }
        .padding(.vertical, Metrics.spacingTight)
    }

    private func libraryRow(_ row: SkillLibraryRow) -> some View {
        HStack(alignment: .top, spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                HStack(spacing: Metrics.spacing) {
                    Text(row.kind == .plugin ? row.name : "/" + row.name)
                        .font(Typo.codeSmall)
                        .lineLimit(1)
                    Text(SkillsWording.kindLabel(row))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                if !row.detail.isEmpty {
                    Text(row.detail)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(2)
                }
                Text(SkillLibrary.harnessLine(row.harnesses))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.accent)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Metrics.spacingTight)
        .contentShape(Rectangle())
    }
}
