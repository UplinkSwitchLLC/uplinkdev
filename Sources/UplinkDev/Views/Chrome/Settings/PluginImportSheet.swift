import SwiftUI
import Core

struct PluginImportSheet: View {
    let model: SkillLibraryModel
    var onDone: () -> Void

    @State private var link = ""
    @State private var chosen: String?
    @State private var installsIntoClaude: Bool
    @State private var shares: Bool
    @State private var account: AgentAccountID?
    private let fetchesAtOnce: Bool

    init(model: SkillLibraryModel, link: String = "", ticked: Bool = false, fetchesAtOnce: Bool = false, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
        self.fetchesAtOnce = fetchesAtOnce
        _link = State(initialValue: link)
        _installsIntoClaude = State(initialValue: ticked)
        _shares = State(initialValue: ticked)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: Metrics.spacing) {
                        TextField("Link", text: $link, prompt: Text(SkillsWording.linkPrompt))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .onSubmit(fetch)
                        Button(SkillsWording.fetch, action: fetch)
                            .disabled(link.isEmpty || model.phase == .fetching || model.phase == .installing)
                    }
                    if case .failed(let message) = model.phase {
                        Text(message).font(Typo.caption).foregroundStyle(Palette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.phase == .fetching || model.phase == .installing {
                        ProgressView().controlSize(.small)
                    }
                } header: {
                    Text(SkillsWording.importTitle)
                } footer: {
                    Text(SkillsWording.linkFooter).settingsFootnote()
                }

                if case .preview(let fetched) = model.phase {
                    preview(fetched)
                }
                if case .done(let report) = model.phase {
                    Section {
                        ForEach(report.lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                        steps(report.steps)
                    } header: {
                        Text(report.plugin)
                    }
                }
            }
            .settingsForm()

            HStack {
                Spacer()
                Button(isFinished ? "Done" : "Cancel", role: .cancel, action: onDone)
                    .keyboardShortcut(.cancelAction)
                if case .preview(let fetched) = model.phase {
                    Button(SkillsWording.install) {
                        let choice = PluginImportChoice(
                            plugin: plugin(in: fetched)?.name ?? "",
                            installsIntoClaude: installsIntoClaude,
                            account: model.claudeAccounts.first { $0.id == account } ?? model.claudeAccounts.first,
                            shares: shares
                        )
                        Task { await model.install(choice) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plugin(in: fetched) == nil || !(installsIntoClaude || shares))
                }
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 640)
        .frame(minHeight: 680)
        .task {
            if fetchesAtOnce, model.phase == .idle { fetch() }
        }
    }

    private var isFinished: Bool {
        if case .done = model.phase { return true }
        return false
    }

    private func fetch() {
        chosen = nil
        Task { await model.fetch(link) }
    }

    private func plugin(in fetched: PluginFetched) -> PluginContents? {
        let plugins = fetched.archive.plugins
        return plugins.first { $0.name == chosen } ?? plugins.first
    }

    @ViewBuilder
    private func preview(_ fetched: PluginFetched) -> some View {
        if case .marketplace(let name, let listings) = fetched.archive {
            Section {
                Picker("Plugin", selection: Binding(get: { plugin(in: fetched)?.name }, set: { chosen = $0 })) {
                    ForEach(listings.filter { $0.contents != nil }) { listing in
                        Text(listing.name).tag(String?.some(listing.name))
                    }
                }
                ForEach(listings.filter { $0.contents == nil }) { listing in
                    VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                        Text(listing.name)
                        Text(SkillsWording.elsewhere).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
            } header: {
                Text("Marketplace \(name)")
            }
        }
        if let plugin = plugin(in: fetched) {
            contents(plugin)
            choices(plugin, fetched: fetched)
        }
    }

    @ViewBuilder
    private func contents(_ plugin: PluginContents) -> some View {
        Section {
            if !plugin.detail.isEmpty { Text(plugin.detail).fixedSize(horizontal: false, vertical: true) }
            Text(SkillsWording.counts(plugin)).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            parts("Skill", plugin.skills)
            parts("Command", plugin.commands, prefix: "/")
            parts("Agent", plugin.agents)
        } header: {
            Text(plugin.name + (plugin.version.map { " \($0)" } ?? ""))
        }
        Section {
            if plugin.hooks.isEmpty {
                Text(SkillsWording.noHooks).settingsFootnote()
            } else {
                Label(SkillsWording.hooksWarning, systemImage: "exclamationmark.triangle.fill")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(plugin.hooks) { hook in
                    VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                        Text(SkillsWording.hookHeading(hook)).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        Text(hook.command)
                            .font(Typo.codeSmall)
                            .foregroundStyle(hook.runsOnThisMac ? Palette.warning : Palette.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } header: {
            Text("Hooks")
        }
        if !plugin.mcpServers.isEmpty {
            Section {
                ForEach(plugin.mcpServers) { server in
                    VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                        Text("\(server.name) \(MCPHubWording.shortTransport(server.transport.kind))")
                        Text(server.transport.target)
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.textSecondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } header: {
                Text("MCP servers")
            } footer: {
                Text(SkillsWording.serversNote).settingsFootnote()
            }
        }
    }

    @ViewBuilder
    private func parts(_ title: String, _ parts: [PluginPart], prefix: String = "") -> some View {
        ForEach(parts) { part in
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text("\(title) \(prefix)\(part.name)").font(Typo.codeSmall)
                if !part.detail.isEmpty {
                    Text(part.detail).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(2)
                }
            }
        }
    }

    @ViewBuilder
    private func choices(_ plugin: PluginContents, fetched: PluginFetched) -> some View {
        let plan = ClaudePluginInstall.plan(plugin: plugin.name, in: fetched.archive, from: fetched.source)
        Section {
            Toggle(SkillsWording.installIntoClaude, isOn: $installsIntoClaude)
            if installsIntoClaude {
                if model.claudeAccounts.count > 1 {
                    Picker(SkillsWording.account, selection: $account) {
                        ForEach(model.claudeAccounts, id: \.id) { home in
                            Text(SkillsWording.accountLabel(home)).tag(AgentAccountID?.some(home.id))
                        }
                    }
                }
                switch plan {
                case .run(_, let steps):
                    self.steps(steps.map(ClaudePluginInstall.shown))
                case .byHand(let reason, let steps):
                    Text(reason).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    self.steps(steps)
                }
            }
        } footer: {
            Text(SkillsWording.installIntoClaudeFooter).settingsFootnote()
        }
        Section {
            Toggle(SkillsWording.share, isOn: $shares)
        } footer: {
            Text(SkillsWording.shareFooter).settingsFootnote()
        }
    }

    @ViewBuilder
    private func steps(_ steps: [String]) -> some View {
        if !steps.isEmpty {
            Text(steps.joined(separator: "\n"))
                .font(Typo.codeSmall)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
