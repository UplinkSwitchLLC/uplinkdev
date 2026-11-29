import Core
import SwiftUI

struct GatewayProviderDraft: Identifiable {
    let id = UUID()
    var provider: GatewayProvider?
    var taken: Set<GatewayProviderID>
    var hasKey: Bool
}

struct GatewayProviderEditor: View {
    var onSave: (GatewayProvider, String?) -> Void
    var onCancel: () -> Void

    private let isNew: Bool
    private let taken: Set<GatewayProviderID>
    private let hadKey: Bool

    @State private var provider: GatewayProvider
    @State private var key = ""
    @State private var outcome = GatewayModel.Discovery.idle
    @State private var editingModel: GatewayModelDraft?

    init(
        draft: GatewayProviderDraft,
        onSave: @escaping (GatewayProvider, String?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onSave = onSave
        self.onCancel = onCancel
        isNew = draft.provider == nil
        taken = draft.taken
        hadKey = draft.hasKey
        _provider = State(initialValue: draft.provider ?? GatewayProvider(
            id: GatewayProviderID(""), displayName: "", wire: .openAIChat,
            baseURL: GatewayWireProtocol.openAIChat.defaultBaseURL
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Provider") {
                    TextField("Name", text: $provider.displayName, prompt: Text("OpenRouter"))
                    Picker("Protocol", selection: wireBinding) {
                        ForEach(GatewayWireProtocol.allCases) { wire in
                            Text(wire.label).tag(wire)
                        }
                    }
                    TextField("Base URL", text: $provider.baseURL, prompt: Text(provider.wire.defaultBaseURL))
                    SecureField("API key", text: $key, prompt: Text(hadKey ? "Saved in the Keychain. Type to replace it." : "sk-\u{2026}"))
                    Picker("Sends the key as", selection: $provider.authStyle) {
                        ForEach(GatewayAuthStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                }

                Section("Extra headers") {
                    ForEach($provider.headers.indices, id: \.self) { index in
                        HStack(spacing: Metrics.spacingWide) {
                            TextField("Name", text: $provider.headers[index].name, prompt: Text("HTTP-Referer"))
                                .labelsHidden()
                            TextField("Value", text: $provider.headers[index].value, prompt: Text("value"))
                                .labelsHidden()
                            Button {
                                provider.headers.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove this header")
                        }
                    }
                    Button("Add Header") { provider.headers.append(GatewayHeader(name: "", value: "")) }
                }

                Section {
                    HStack(spacing: Metrics.gutter) {
                        Button("Test & Fetch Models") { Task { await test() } }
                            .disabled(outcome == .asking || !isSound)
                        discoveryLine
                        Spacer()
                    }
                    Toggle("List the models the provider reports", isOn: $provider.discoversModels)
                    if !provider.discovered.isEmpty {
                        Text(provider.discovered.joined(separator: ", "))
                            .font(Typo.codeTiny)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(6)
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("Models the provider lists")
                }

                Section {
                    ForEach(provider.models) { definition in
                        HStack(spacing: Metrics.gutter) {
                            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                                Text(definition.title).font(Typo.codeSmall).lineLimit(1)
                                Text(summary(of: definition))
                                    .font(Typo.caption)
                                    .foregroundStyle(Palette.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("Edit\u{2026}") { editingModel = GatewayModelDraft(definition: definition) }
                            Button("Delete", role: .destructive) {
                                provider.models.removeAll { $0.model == definition.model }
                            }
                        }
                    }
                    Button("Add Model\u{2026}") { editingModel = GatewayModelDraft(definition: nil) }
                } header: {
                    Text("Models defined here")
                } footer: {
                    Text(
                        "Models come from the provider's own list, with what it says of each. Define one here only when the "
                            + "provider has no list, or its list cannot be read, or to set a value by hand. A model with no price is not counted against a budget."
                    )
                        .settingsFootnote()
                }
            }
            .settingsForm()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(finished, key.isEmpty ? nil : key) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isSound)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 560, height: 680)
        .sheet(item: $editingModel) { draft in
            GatewayModelEditor(draft: draft, offered: provider.discovered) { definition in
                if let original = draft.definition,
                   let index = provider.models.firstIndex(where: { $0.model == original.model }) {
                    provider.models[index] = definition
                } else {
                    provider.models.removeAll { $0.model == definition.model }
                    provider.models.append(definition)
                }
                editingModel = nil
            } onCancel: {
                editingModel = nil
            }
        }
    }

    @ViewBuilder
    private var discoveryLine: some View {
        switch outcome {
        case .idle:
            EmptyView()
        case .asking:
            ProgressView().controlSize(.small)
        case .found(let count):
            Label(GatewaySettingsWording.discovery(found: count), systemImage: "checkmark.circle")
                .foregroundStyle(Palette.positive)
                .font(Typo.caption)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle")
                .foregroundStyle(Palette.negative)
                .font(Typo.caption)
                .lineLimit(3)
        }
    }

    private var finished: GatewayProvider {
        var saved = provider
        saved.displayName = saved.displayName.trimmingCharacters(in: .whitespaces)
        saved.headers.removeAll { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        if isNew { saved.id = GatewayProvider.slug(for: saved.displayName, taken: taken) }
        return saved
    }

    private var isSound: Bool {
        let scheme = URL(string: provider.trimmedBase)?.scheme?.lowercased()
        return !provider.displayName.trimmingCharacters(in: .whitespaces).isEmpty && (scheme == "http" || scheme == "https")
    }

    private var wireBinding: Binding<GatewayWireProtocol> {
        Binding(
            get: { provider.wire },
            set: { wire in
                if provider.baseURL.isEmpty || provider.baseURL == provider.wire.defaultBaseURL {
                    provider.baseURL = wire.defaultBaseURL
                }
                provider.wire = wire
            }
        )
    }

    private func summary(of definition: GatewayModelDefinition) -> String {
        var parts: [String] = []
        if let window = definition.contextWindow { parts.append("\(WireInspectorRow.count(window)) context") }
        if let input = definition.inputPrice, let output = definition.outputPrice {
            parts.append("$\(GatewaySettingsWording.plain(input)) in, $\(GatewaySettingsWording.plain(output)) out per 1M")
        } else {
            parts.append("no price")
        }
        if definition.supportsTools { parts.append("tools") }
        if definition.supportsReasoning { parts.append("reasoning") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func test() async {
        outcome = .asking
        let asked = finished
        outcome = await GatewayModel.shared.testAndFetch(asked, key: key)
        if case .found = outcome, let names = GatewayModel.shared.lastDiscovered[asked.id] {
            provider.discovered = names
        }
    }
}

struct GatewayModelDraft: Identifiable {
    let id = UUID()
    var definition: GatewayModelDefinition?
}

struct GatewayModelEditor: View {
    var onSave: (GatewayModelDefinition) -> Void
    var onCancel: () -> Void

    private let offered: [String]

    @State private var definition: GatewayModelDefinition
    @State private var contextWindow: String
    @State private var maxOutput: String
    @State private var inputPrice: String
    @State private var cachedPrice: String
    @State private var outputPrice: String

    init(
        draft: GatewayModelDraft,
        offered: [String],
        onSave: @escaping (GatewayModelDefinition) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onSave = onSave
        self.onCancel = onCancel
        self.offered = offered
        let definition = draft.definition ?? GatewayModelDefinition(model: "")
        _definition = State(initialValue: definition)
        _contextWindow = State(initialValue: definition.contextWindow.map(String.init) ?? "")
        _maxOutput = State(initialValue: definition.maxOutputTokens.map(String.init) ?? "")
        _inputPrice = State(initialValue: definition.inputPrice.map(GatewaySettingsWording.plain) ?? "")
        _cachedPrice = State(initialValue: definition.cachedInputPrice.map(GatewaySettingsWording.plain) ?? "")
        _outputPrice = State(initialValue: definition.outputPrice.map(GatewaySettingsWording.plain) ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Model") {
                    if offered.isEmpty {
                        TextField("Model id", text: $definition.model, prompt: Text("the id the provider expects"))
                        Text("This provider lists no models the gateway could read, so the id is typed.")
                            .settingsFootnote()
                    } else {
                        Picker("Model", selection: $definition.model) {
                            if !offered.contains(definition.model) {
                                Text(definition.model.isEmpty ? "Choose\u{2026}" : definition.model).tag(definition.model)
                            }
                            ForEach(offered, id: \.self) { name in
                                Text(name).tag(name)
                            }
                        }
                    }
                    TextField("Display name", text: $definition.displayName, prompt: Text("Optional"))
                    TextField("Context window, tokens", text: $contextWindow, prompt: Text("200000"))
                    TextField("Maximum output, tokens", text: $maxOutput, prompt: Text("8192"))
                }
                Section {
                    TextField("Fresh input", text: $inputPrice, prompt: Text("3.00"))
                    TextField("Cached input", text: $cachedPrice, prompt: Text("0.30"))
                    TextField("Output", text: $outputPrice, prompt: Text("15.00"))
                } header: {
                    Text("Price in dollars per million tokens")
                }
                Section("What it can do") {
                    Toggle("Tool calls", isOn: $definition.supportsTools)
                    Toggle("Reasoning", isOn: $definition.supportsReasoning)
                }
            }
            .settingsForm()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(finished) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(definition.model.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 460, height: 520)
    }

    private var finished: GatewayModelDefinition {
        var saved = definition
        saved.model = saved.model.trimmingCharacters(in: .whitespaces)
        saved.contextWindow = GatewaySettingsWording.whole(contextWindow)
        saved.maxOutputTokens = GatewaySettingsWording.whole(maxOutput)
        saved.inputPrice = GatewaySettingsWording.number(inputPrice)
        saved.cachedInputPrice = GatewaySettingsWording.number(cachedPrice)
        saved.outputPrice = GatewaySettingsWording.number(outputPrice)
        return saved
    }
}
