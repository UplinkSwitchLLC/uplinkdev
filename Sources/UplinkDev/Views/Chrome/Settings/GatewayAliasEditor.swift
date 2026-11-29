import Core
import SwiftUI

struct GatewayAliasDraft: Identifiable {
    let id = UUID()
    var alias: GatewayModelAlias?

    var original: String? { alias?.alias }
}

struct GatewayAliasEditor: View {
    var onSave: (GatewayModelAlias) -> Void
    var onCancel: () -> Void

    private let providers: [GatewayProvider]

    @State private var alias: GatewayModelAlias
    @State private var ceiling: String

    init(
        draft: GatewayAliasDraft,
        providers: [GatewayProvider],
        onSave: @escaping (GatewayModelAlias) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onSave = onSave
        self.onCancel = onCancel
        self.providers = providers
        let first = providers.first
        let alias = draft.alias ?? GatewayModelAlias(
            alias: "",
            primary: GatewayRouteTarget(
                provider: first?.id ?? GatewayProviderID(""), model: first?.modelNames.first ?? ""
            )
        )
        _alias = State(initialValue: alias)
        _ceiling = State(initialValue: alias.maxRequestCost.map(GatewaySettingsWording.plain) ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Alias", text: $alias.alias, prompt: Text("fast"))
                } header: {
                    Text("What the client asks for")
                } footer: {
                    Text("Any name without a slash: fast, abliterated, local-27b, or a model id a harness insists on.")
                        .settingsFootnote()
                }

                Section("Routes to") {
                    GatewayTargetFields(target: $alias.primary, providers: providers)
                }

                Section {
                    ForEach($alias.fallbacks.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: Metrics.spacing) {
                            GatewayTargetFields(target: $alias.fallbacks[index], providers: providers)
                            Button("Remove This Fallback", role: .destructive) { alias.fallbacks.remove(at: index) }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Add Fallback") {
                        alias.fallbacks.append(GatewayRouteTarget(
                            provider: providers.first?.id ?? GatewayProviderID(""), model: ""
                        ))
                    }
                    Toggle(isOn: $alias.failsOver) {
                        Text("Fail over on a rate limit or a server fault")
                        Text("429, 408 and 5xx move to the next route. A refusal of the request itself is returned as it is.")
                    }
                    Toggle(isOn: $alias.pinsConversations) {
                        Text("Keep a conversation on the provider that answered it")
                        Text("Later turns of the same conversation go to that provider first, so its prompt cache is reused.")
                    }
                    TextField("Most a fallback may cost per request, dollars", text: $ceiling, prompt: Text("No guard"))
                } header: {
                    Text("Fallbacks, in order")
                }
            }
            .settingsForm()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(finished) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isSound)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 520, height: 640)
    }

    private var finished: GatewayModelAlias {
        var saved = alias
        saved.alias = saved.alias.trimmingCharacters(in: .whitespaces)
        saved.maxRequestCost = GatewaySettingsWording.number(ceiling)
        return saved
    }

    private var isSound: Bool {
        let name = alias.alias.trimmingCharacters(in: .whitespaces)
        return !name.isEmpty && !name.contains("/")
            && alias.targets.allSatisfy { !$0.model.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

struct GatewayTargetFields: View {
    @Binding var target: GatewayRouteTarget
    let providers: [GatewayProvider]

    private var offered: [String] {
        providers.first { $0.id == target.provider }?.modelNames ?? []
    }

    var body: some View {
        Picker("Provider", selection: $target.provider) {
            ForEach(providers) { provider in
                Text(provider.title).tag(provider.id)
            }
        }
        if offered.isEmpty {
            TextField("Model", text: $target.model, prompt: Text("the id the provider expects"))
            Text("This provider lists no models the gateway could read, so the id is typed.")
                .settingsFootnote()
        } else {
            Picker("Model", selection: $target.model) {
                if !offered.contains(target.model) {
                    Text(target.model.isEmpty ? "Choose\u{2026}" : target.model).tag(target.model)
                }
                ForEach(offered, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
        }
        Picker("Reasoning effort", selection: effortBinding) {
            Text("As the client asked").tag("")
            ForEach(GatewayReasoning.efforts, id: \.self) { effort in
                Text(effort).tag(effort)
            }
        }
    }

    private var effortBinding: Binding<String> {
        Binding(
            get: { target.reasoningEffort ?? "" },
            set: { target.reasoningEffort = $0.isEmpty ? nil : $0 }
        )
    }
}
