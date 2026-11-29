import SwiftUI
import Core

struct CataloguePluginsSheet: View {
    let model: CatalogueModel
    var onInstall: (CataloguePlugin) -> Void
    var onDone: () -> Void

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            TextField("Search", text: $model.search, prompt: Text(CatalogueWording.searchPlugins))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .padding(Metrics.gutter)

            Form {
                Section {
                    let shown = model.plugins
                    if shown.isEmpty {
                        Text(CatalogueWording.nothingMatches).settingsFootnote()
                    } else {
                        ForEach(shown) { plugin in
                            row(plugin)
                        }
                    }
                } header: {
                    Text(CatalogueWording.pluginsTitle)
                } footer: {
                    Text(CatalogueWording.pluginsFooter).settingsFootnote()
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

    private func row(_ plugin: CataloguePlugin) -> some View {
        HStack(alignment: .top, spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text(plugin.name).lineLimit(1)
                Text(plugin.purpose)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(plugin.adds)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(plugin.source?.shown ?? plugin.link)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Metrics.spacing)
            if model.isInstalled(plugin) {
                Text(CatalogueWording.installed).font(Typo.caption).foregroundStyle(Palette.positive)
            } else {
                Button(CatalogueWording.install) { onInstall(plugin) }
                    .accessibilityLabel("Install \(plugin.name)")
            }
        }
        .padding(.vertical, Metrics.spacingTight)
    }
}
