import SwiftUI
import Core

struct ModelPresetDraft: Identifiable {
    let id = UUID()
    var preset: ModelPreset
}

struct ModelPresetEditor: View {
    var onSave: (ModelPreset) -> Void
    var onCancel: () -> Void
    var loads = true

    @Environment(AppModel.self) private var app
    @State private var preset: ModelPreset
    @State private var outputStyles = ComposerOutputStyleCatalog.forDefaultAccount()
    @State private var skillQuery = ""

    private typealias Words = LaunchPresetEditorWording

    init(
        draft: ModelPresetDraft,
        loads: Bool = true,
        onSave: @escaping (ModelPreset) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onSave = onSave
        self.onCancel = onCancel
        self.loads = loads
        _preset = State(initialValue: draft.preset)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $preset.name, prompt: Text("Opus 5 High"))

                    SettingsRow("Model") {
                        ModelAndEffortPickers(
                            model: $preset.model, effort: $preset.effort, backend: backendBinding,
                            offersAgentDefault: true
                        )
                    }

                    if preset.backend == .claudeCode {
                        Picker(selection: $preset.outputStyle) {
                            ForEach(outputStyles.options(includingCurrent: preset.outputStyle)) { option in
                                Text(option.label).tag(option.id)
                            }
                        } label: {
                            Text("Output style")
                            Text("From the default Claude Code account")
                        }
                    }

                    Picker(LaunchPresetSummary.approvalTitle, selection: $preset.permissionMode) {
                        ForEach(ComposerControls(agentKind: preset.backend).permissionModeChoices) { choice in
                            Text(choice.label).tag(choice.mode)
                        }
                    }
                }

                Section {
                    if preset.backend == .claudeCode {
                        Picker(selection: $preset.account) {
                            Text(Words.projectAccount).tag(LaunchAccount?.none)
                            Text(Words.pool).tag(LaunchAccount?.some(.pool))
                            ForEach(claudeAccounts, id: \.id) { account in
                                Text(account.name).tag(LaunchAccount?.some(.named(account.id)))
                            }
                        } label: {
                            Text(Words.account)
                            Text(Words.accountFootnote)
                        }
                    }

                    TextField(Words.baseBranch, text: baseBranchBinding, prompt: Text(Words.baseBranchPlaceholder))

                    LabeledContent(Words.count) {
                        HStack(spacing: Metrics.spacing) {
                            Text(Words.countValue(preset.parallelCount))
                                .monospacedDigit()
                            Stepper(Words.count, value: countBinding, in: ModelPreset.counts)
                                .labelsHidden()
                        }
                    }
                } header: {
                    Text("Launch")
                } footer: {
                    Text(Words.baseBranchFootnote).settingsFootnote()
                }

                mcpSection
                skillsSection
            }
            .settingsForm()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let name = ModelPreset.cleanName(preset.name) else { return }
                    var saved = preset.settlingLaunchFields()
                    saved.name = name
                    onSave(saved)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ModelPreset.cleanName(preset.name) == nil)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 560, height: 700)
        .task {
            guard loads else { return }
            await outputStyles.refreshIfStale(project: nil)
            await MCPHubModel.shared.load(from: app.store)
            if !SkillLibraryModel.shared.isLoaded { await SkillLibraryModel.shared.load(from: app.store, project: nil) }
        }
    }

    private var mcpSection: some View {
        Section {
            Picker(Words.mcpServers, selection: mcpModeBinding) {
                Text(Words.mcpDefault).tag(false)
                Text(Words.mcpChosen).tag(true)
            }
            if let chosen = preset.mcpServers {
                if MCPHubModel.shared.servers.isEmpty {
                    Text(Words.noServers).settingsFootnote()
                }
                ForEach(MCPHubModel.shared.servers) { server in
                    Toggle(server.name, isOn: Binding(
                        get: { chosen.contains(server.id) },
                        set: { _ in preset.mcpServers = Words.toggling(server.id, in: chosen) }
                    ))
                    .toggleStyle(.checkbox)
                }
            }
        }
    }

    private var skillsSection: some View {
        Section {
            TextField(Words.skillSearch, text: $skillQuery)
            let choices = Words.skillChoices(
                SkillLibraryModel.shared.rows, for: preset.backend, matching: skillQuery, keeping: preset.launchSkills
            )
            if choices.isEmpty {
                Text(Words.noSkills).settingsFootnote()
            }
            ForEach(choices) { row in
                Toggle(isOn: Binding(
                    get: { preset.launchSkills.contains(row.name) },
                    set: { _ in preset.skills = Words.toggling(row.name, in: preset.launchSkills) }
                )) {
                    Text(row.name)
                    Text(row.detail).lineLimit(1)
                }
                .toggleStyle(.checkbox)
            }
        } header: {
            Text(Words.skills)
        } footer: {
            Text(Words.skillsFootnote).settingsFootnote()
        }
    }

    private var claudeAccounts: [(id: AgentAccountID, name: String)] {
        LaunchAccountFacts.claudeAccounts(in: app.agentAccounts.standings)
    }

    private var backendBinding: Binding<AgentKind> {
        Binding(
            get: { preset.backend },
            set: { kind in
                preset.backend = kind
                preset.permissionMode = preset.permissionMode.nearest(on: kind)
            }
        )
    }

    private var baseBranchBinding: Binding<String> {
        Binding(get: { preset.baseBranch ?? "" }, set: { preset.baseBranch = $0 })
    }

    private var countBinding: Binding<Int> {
        Binding(get: { preset.parallelCount }, set: { preset.count = $0 })
    }

    private var mcpModeBinding: Binding<Bool> {
        Binding(
            get: { preset.mcpServers != nil },
            set: { chooses in
                preset.mcpServers = chooses
                    ? MCPHubModel.shared.servers.filter(\.isEnabled).map(\.id)
                    : nil
            }
        )
    }
}
