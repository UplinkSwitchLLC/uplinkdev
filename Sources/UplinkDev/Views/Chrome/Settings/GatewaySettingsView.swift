import Core
import SwiftUI

struct GatewaySettingsView: View {
    @Environment(AppModel.self) private var app

    @State private var editingProvider: GatewayProviderDraft?
    @State private var editingAlias: GatewayAliasDraft?
    @State private var showingModels: GatewayModelsDraft?
    @State private var portText = ""

    private var gateway: GatewayModel { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if let failure = gateway.saveFailure {
                ErrorBanner(title: "Could not save the gateway's settings", message: failure) {
                    gateway.dismissSaveFailure()
                }
                .padding(Metrics.inset)
            }
            Form {
                statusSection
                providersSection
                aliasesSection
                budgetSection
                inspectorSection
                NativeAgentSettingsSection()
                NativeWebToolsSection()
            }
            .settingsForm()
            .disabled(!gateway.isLoaded)
        }
        .onAppear { portText = String(gateway.configuration.port) }
        .sheet(item: $editingProvider) { draft in
            GatewayProviderEditor(draft: draft) { provider, key in
                gateway.save(provider, key: key)
                editingProvider = nil
            } onCancel: {
                editingProvider = nil
            }
        }
        .sheet(item: $showingModels) { draft in
            GatewayModelsSheet(providerID: draft.provider) { showingModels = nil }
        }
        .sheet(item: $editingAlias) { draft in
            GatewayAliasEditor(draft: draft, providers: gateway.configuration.providers) { alias in
                gateway.save(alias, replacing: draft.original)
                editingAlias = nil
            } onCancel: {
                editingAlias = nil
            }
        }
    }

    private var statusSection: some View {
        Section {
            HStack(spacing: Metrics.spacingWide) {
                GatewayStatusDot(state: gateway.status.state)
                Text(gateway.status.sentence)
                Spacer()
                Toggle("Run the gateway", isOn: enabledBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityLabel("Run the gateway")
            }

            SettingsRow("Port") {
                HStack(spacing: Metrics.gutter) {
                    TextField("Port", text: $portText)
                        .labelsHidden()
                        .frame(width: 90)
                        .onSubmit(applyPort)
                    Button("Apply", action: applyPort)
                        .disabled(UInt16(portText) == nil || UInt16(portText) == gateway.configuration.port)
                }
            }

            if let openAI = gateway.status.openAIBaseURL, let anthropic = gateway.status.anthropicBaseURL {
                GatewayCopyRow(title: "OpenAI base URL", value: openAI)
                GatewayCopyRow(title: "Anthropic base URL", value: anthropic)
                GatewayCopyRow(title: "Owner token", value: gateway.ownerToken, isSecret: true)
                SettingsRow("") {
                    Button("Regenerate Owner Token", role: .destructive) { gateway.regenerateOwnerToken() }
                }
            }
        } header: {
            Text("Loopback gateway")
        } footer: {
            Text(
                "Listens on this Mac only. Every workspace gets a token of its own, so each request is counted "
                    + "against the workspace that made it. The owner token is for a client you start yourself."
            )
            .settingsFootnote()
        }
    }

    private var providersSection: some View {
        Section {
            if gateway.configuration.providers.isEmpty {
                Text("No providers yet. Add one with its base URL and key, then fetch its models.")
                    .settingsFootnote()
            }
            ForEach(gateway.configuration.providers) { provider in
                providerRow(provider)
            }
            Button("Add Provider\u{2026}") {
                editingProvider = GatewayProviderDraft(
                    provider: nil, taken: Set(gateway.configuration.providers.map(\.id)), hasKey: false
                )
            }
        } header: {
            Text("Providers")
        } footer: {
            Text("Keys are kept in the Keychain. Everything else about a provider is kept with the app's settings. Each provider's models are read from its own list when the gateway starts and when the provider is saved; Models shows what is known of each one and where that came from.")
                .settingsFootnote()
        }
    }

    private func providerRow(_ provider: GatewayProvider) -> some View {
        HStack(spacing: Metrics.gutter) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                HStack(spacing: Metrics.spacing) {
                    Text(provider.title).lineLimit(1)
                    if !provider.isEnabled {
                        Text("Off").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    }
                }
                Text(GatewaySettingsWording.providerSummary(provider, hasKey: gateway.keyed.contains(provider.id)))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                if let failure = gateway.catalogue(of: provider.id)?.failure {
                    Label("Its model list could not be read: \(failure)", systemImage: "exclamationmark.triangle")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.negative)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: Metrics.spacing)
            Button("Models\u{2026}") { showingModels = GatewayModelsDraft(provider: provider.id) }
            Menu {
                Button("Edit\u{2026}") { edit(provider) }
                Button("Refresh Models") { Task { await gateway.refresh(provider) } }
                    .disabled(!provider.discoversModels || !provider.isEnabled)
                Button(provider.isEnabled ? "Turn Off" : "Turn On") {
                    gateway.change { configuration in
                        guard let index = configuration.providers.firstIndex(where: { $0.id == provider.id }) else { return }
                        configuration.providers[index].isEnabled.toggle()
                    }
                }
                Divider()
                Button("Delete", role: .destructive) { gateway.delete(provider) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(provider.title)")
        }
        .padding(.vertical, Metrics.spacingTight)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { edit(provider) }
    }

    private func edit(_ provider: GatewayProvider) {
        editingProvider = GatewayProviderDraft(
            provider: provider,
            taken: Set(gateway.configuration.providers.map(\.id)).subtracting([provider.id]),
            hasKey: gateway.keyed.contains(provider.id)
        )
    }

    private var aliasesSection: some View {
        Section {
            if gateway.configuration.aliases.isEmpty {
                Text("No aliases yet. Without one, a model is addressed as provider/model.")
                    .settingsFootnote()
            }
            ForEach(gateway.configuration.aliases) { alias in
                HStack(spacing: Metrics.gutter) {
                    VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                        Text(alias.alias).font(Typo.code).lineLimit(1)
                        Text(GatewaySettingsWording.aliasSummary(alias))
                            .font(Typo.caption)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: Metrics.spacing)
                    Button("Edit\u{2026}") { editingAlias = GatewayAliasDraft(alias: alias) }
                    Button("Delete", role: .destructive) { gateway.delete(alias) }
                }
                .padding(.vertical, Metrics.spacingTight)
            }
            Button("Add Alias\u{2026}") { editingAlias = GatewayAliasDraft(alias: nil) }
                .disabled(gateway.configuration.providers.isEmpty)
            ForEach(Array(gateway.configuration.problems.enumerated()), id: \.offset) { _, problem in
                Label(problem.sentence, systemImage: "exclamationmark.triangle")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.warning)
            }
        } header: {
            Text("Model aliases and routing")
        } footer: {
            Text(
                "An alias is the model name a client asks for. It routes to one provider's model, and on a rate "
                    + "limit or a server fault to the fallbacks in order. A conversation that has started on a "
                    + "provider stays on it, which keeps that provider's prompt cache warm."
            )
            .settingsFootnote()
        }
    }

    private var budgetSection: some View {
        Section {
            GatewayMoneyField(title: "Every workspace together, per day", value: budgetBinding(\.globalDaily))
            GatewayMoneyField(title: "Each workspace, per day", value: budgetBinding(\.workspaceDaily))
            SettingsRow("Spent today", value: GatewayBudget.dollars(gateway.spentToday))
        } header: {
            Text("Daily budgets")
        } footer: {
            Text(
                "When a budget is spent the gateway answers 402 before the provider is called. Leave a field "
                    + "empty for no limit. Only models with a price are counted."
            )
            .settingsFootnote()
        }
    }

    private var inspectorSection: some View {
        Section {
            Toggle(isOn: captureBinding) {
                Text("Keep request and response bodies")
                Text("The raw JSON of each request, in memory only, for the Wire tab of a workspace.")
            }
            Stepper(value: limitBinding, in: 20 ... 2_000, step: 20) {
                Text("Remember the last \(gateway.configuration.captureLimit) requests")
            }
        } header: {
            Text("Wire inspector")
        }
    }

    private func applyPort() {
        guard let port = UInt16(portText) else { return }
        gateway.change { $0.port = port }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { gateway.configuration.isEnabled },
            set: { on in MainActor.assumeIsolated { gateway.change { $0.isEnabled = on } } }
        )
    }

    private var captureBinding: Binding<Bool> {
        Binding(
            get: { gateway.configuration.capturesBodies },
            set: { on in MainActor.assumeIsolated { gateway.change { $0.capturesBodies = on } } }
        )
    }

    private var limitBinding: Binding<Int> {
        Binding(
            get: { gateway.configuration.captureLimit },
            set: { limit in MainActor.assumeIsolated { gateway.change { $0.captureLimit = limit } } }
        )
    }

    private func budgetBinding(_ path: WritableKeyPath<GatewayBudgetLimits, Double?>) -> Binding<Double?> {
        Binding(
            get: { gateway.configuration.budget[keyPath: path] },
            set: { value in MainActor.assumeIsolated { gateway.change { $0.budget[keyPath: path] = value } } }
        )
    }
}

struct GatewayStatusDot: View {
    let state: GatewayStatus.State

    var body: some View {
        Circle()
            .fill(tint)
            .frame(width: Metrics.dot, height: Metrics.dot)
            .accessibilityHidden(true)
    }

    private var tint: Color {
        switch state {
        case .running: Palette.positive
        case .failed: Palette.negative
        case .stopped, .disabled: Palette.textTertiary
        }
    }
}

struct GatewayCopyRow: View {
    let title: String
    let value: String
    var isSecret = false

    @State private var isRevealed = false

    var body: some View {
        SettingsRow(title) {
            HStack(spacing: Metrics.spacingWide) {
                Text(isSecret && !isRevealed ? String(repeating: "\u{2022}", count: 24) : value)
                    .font(Typo.codeSmall)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if isSecret {
                    Button(isRevealed ? "Hide" : "Show") { isRevealed.toggle() }
                        .buttonStyle(.borderless)
                }
                CopyButton(text: value, title: "Copy \(title.lowercased())")
            }
        }
    }
}

struct GatewayMoneyField: View {
    let title: String
    @Binding var value: Double?

    @State private var text = ""

    var body: some View {
        SettingsRow(title) {
            HStack(spacing: Metrics.spacingSmall) {
                Text("$")
                    .foregroundStyle(Palette.textSecondary)
                TextField(title, text: $text, prompt: Text("No limit"))
                    .labelsHidden()
                    .frame(width: 110)
                    .onSubmit(commit)
                    .onChange(of: text) { commit() }
            }
        }
        .onAppear { text = value.map(GatewaySettingsWording.plain) ?? "" }
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            value = nil
        } else if let parsed = Double(trimmed), parsed >= 0 {
            value = parsed
        }
    }
}
