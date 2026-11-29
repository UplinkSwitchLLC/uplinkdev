import Core
import SwiftUI

struct GatewayModelsDraft: Identifiable {
    let id = UUID()
    var provider: GatewayProviderID
}

struct GatewayModelsSheet: View {
    let providerID: GatewayProviderID
    var onDone: () -> Void

    @State private var filter = ""
    @State private var editing: GatewayProfileKey?

    private var gateway: GatewayModel { .shared }

    private var provider: GatewayProvider? { gateway.configuration.provider(providerID) }

    var body: some View {
        VStack(spacing: 0) {
            if let provider {
                header(provider)
                Divider()
                list(provider)
            } else {
                Text("This provider is no longer configured.").settingsFootnote().padding(Metrics.gutter)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 640, height: 640)
        .sheet(item: Binding(
            get: { editing.map(GatewayProfileDraft.init) },
            set: { editing = $0?.key }
        )) { draft in
            if let provider {
                GatewayProfileEditor(
                    row: GatewayModelRow.row(for: draft.key, provider: provider, profile: gateway.profiles[draft.key]),
                    profile: gateway.profiles[draft.key] ?? GatewayModelProfile(key: draft.key),
                    wire: provider.wire
                ) { edit in
                    gateway.editProfile(draft.key, edit)
                    editing = nil
                } onCancel: {
                    editing = nil
                }
            }
        }
    }

    private func header(_ provider: GatewayProvider) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing) {
            HStack(spacing: Metrics.gutter) {
                Text(provider.title).font(Typo.title)
                Spacer()
                if gateway.discovery[provider.id] == .asking {
                    ProgressView().controlSize(.small)
                }
                Button("Refresh") { Task { await gateway.refresh(provider) } }
                    .disabled(gateway.discovery[provider.id] == .asking || !provider.discoversModels || !provider.isEnabled)
            }
            GatewayCatalogueLine(provider: provider, status: gateway.catalogue(of: provider.id))
            TextField("Filter", text: $filter, prompt: Text("Filter models"))
                .textFieldStyle(.roundedBorder)
        }
        .padding(Metrics.gutter)
    }

    private func list(_ provider: GatewayProvider) -> some View {
        let rows = gateway.models(of: provider).filter {
            filter.isEmpty || $0.key.model.localizedCaseInsensitiveContains(filter) || $0.title.localizedCaseInsensitiveContains(filter)
        }
        return List(rows) { row in
            GatewayModelRowView(
                row: row,
                report: gateway.probeReports[row.key],
                isProbing: gateway.probing.contains(row.key),
                onTest: { Task { await gateway.probe(provider, model: row.key.model) } },
                onEdit: { editing = row.key }
            )
        }
        .listStyle(.inset)
        .overlay {
            if rows.isEmpty {
                Text(provider.modelNames.isEmpty ? "No models yet. Refresh to read the provider's list." : "No model matches.")
                    .settingsFootnote()
            }
        }
    }
}

private struct GatewayProfileDraft: Identifiable {
    var key: GatewayProfileKey
    var id: GatewayProfileKey { key }
}

struct GatewayCatalogueLine: View {
    let provider: GatewayProvider
    let status: GatewayCatalogueStatus?

    var body: some View {
        if let failure = status?.failure {
            Label("The list could not be read: \(failure) Models defined by hand in Edit are still offered.", systemImage: "exclamationmark.triangle")
                .font(Typo.caption)
                .foregroundStyle(Palette.negative)
                .lineLimit(3)
        } else if !provider.discoversModels {
            Text("Reading the provider's list is switched off for this provider, so its models are the ones defined by hand in Edit.")
                .settingsFootnote()
        } else if let status {
            Text("\(GatewaySettingsWording.discovery(found: status.count)) Read \(status.fetchedAt.formatted(date: .abbreviated, time: .shortened)).")
                .settingsFootnote()
        } else {
            Text("The list has not been read yet. It is read when the gateway starts and when the provider is saved.")
                .settingsFootnote()
        }
    }
}

struct GatewayModelRowView: View {
    let row: GatewayModelRow
    let report: GatewayProbeReport?
    let isProbing: Bool
    var onTest: () -> Void
    var onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingTight) {
            HStack(spacing: Metrics.gutter) {
                VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                    HStack(spacing: Metrics.spacing) {
                        Text(row.key.model).font(Typo.codeSmall).lineLimit(1).textSelection(.enabled)
                        if row.title != row.key.model {
                            Text(row.title).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                        }
                    }
                    facts(row.facts + row.capabilities)
                }
                Spacer(minLength: Metrics.spacing)
                if isProbing { ProgressView().controlSize(.small) }
                Button("Test Model", action: onTest).disabled(isProbing)
                Button("Edit\u{2026}", action: onEdit)
            }
            if let report {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(report.results) { result in
                        Label("\(result.name): \(result.detail)", systemImage: symbol(result.outcome))
                            .font(Typo.caption)
                            .foregroundStyle(tint(result.outcome))
                    }
                    Text("\(report.requests) requests.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
                .padding(.leading, Metrics.gutter)
            }
        }
        .padding(.vertical, Metrics.spacingTight)
    }

    private func facts(_ facts: [GatewayModelRow.Fact]) -> some View {
        Group {
            if facts.isEmpty {
                Text("Nothing known yet. Test the model to find out.")
            } else {
                facts.map(text).reduce(Text("")) { joined, next in Text("\(joined)\(next)   ") }
            }
        }
        .font(Typo.caption)
        .foregroundStyle(Palette.textSecondary)
        .lineLimit(4)
        .accessibilityLabel(facts.map(\.line).joined(separator: ", "))
    }

    private func text(_ fact: GatewayModelRow.Fact) -> Text {
        let mark = fact.isOwnerEdit ? Text("\(Image(systemName: "person.fill")) ").foregroundStyle(Palette.accent) : Text("")
        let said = Text(fact.value.isEmpty || fact.value == "yes" || fact.value == "no" ? fact.name : "\(fact.name) \(fact.value)")
        let source = Text(fact.source.map { " (\($0.label))" } ?? "").foregroundStyle(Palette.textTertiary)
        return Text("\(mark)\(said)\(source)")
    }

    private func symbol(_ outcome: GatewayProbeResult.Outcome) -> String {
        switch outcome {
        case .passed: "checkmark.circle"
        case .failed: "xmark.circle"
        case .skipped: "minus.circle"
        }
    }

    private func tint(_ outcome: GatewayProbeResult.Outcome) -> Color {
        switch outcome {
        case .passed: Palette.positive
        case .failed: Palette.warning
        case .skipped: Palette.textTertiary
        }
    }
}

struct GatewayProfileEditor: View {
    let row: GatewayModelRow
    let original: GatewayModelProfile
    let wire: GatewayWireProtocol
    var onSave: ((inout GatewayModelProfile) -> Void) -> Void
    var onCancel: () -> Void

    @State private var window: String
    @State private var output: String
    @State private var floor: String
    @State private var inputPrice: String
    @State private var cachedPrice: String
    @State private var outputPrice: String
    @State private var limitName: String
    @State private var tools: Bool
    @State private var parallel: Bool
    @State private var vision: Bool
    @State private var reasoning: Bool

    init(
        row: GatewayModelRow,
        profile: GatewayModelProfile,
        wire: GatewayWireProtocol,
        onSave: @escaping ((inout GatewayModelProfile) -> Void) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.row = row
        original = profile
        self.wire = wire
        self.onSave = onSave
        self.onCancel = onCancel
        _window = State(initialValue: profile.contextWindow.map { String($0.value) } ?? "")
        _output = State(initialValue: profile.maxOutputTokens.map { String($0.value) } ?? "")
        _floor = State(initialValue: profile.minimumOutputBudget.map { String($0.value) } ?? "")
        _inputPrice = State(initialValue: profile.inputPrice.map { GatewaySettingsWording.plain($0.value) } ?? "")
        _cachedPrice = State(initialValue: profile.cachedInputPrice.map { GatewaySettingsWording.plain($0.value) } ?? "")
        _outputPrice = State(initialValue: profile.outputPrice.map { GatewaySettingsWording.plain($0.value) } ?? "")
        _limitName = State(initialValue: profile.tokenLimitParameter?.value.rawValue ?? "")
        _tools = State(initialValue: profile.tools?.value ?? true)
        _parallel = State(initialValue: profile.parallelToolCalls?.value ?? false)
        _vision = State(initialValue: profile.vision?.value ?? false)
        _reasoning = State(initialValue: profile.reasoning?.value.isSupported ?? false)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    field("Context window, tokens", $window, original.contextWindow?.source)
                    field("Maximum output, tokens", $output, original.maxOutputTokens?.source)
                    field("Least output a reasoning model needs", $floor, original.minimumOutputBudget?.source)
                    Picker(selection: $limitName) {
                        Text("The protocol's own").tag("")
                        ForEach(GatewayTokenLimitParameter.allCases, id: \.rawValue) { name in
                            Text(name.rawValue).tag(name.rawValue)
                        }
                    } label: {
                        labelled("Output limit sent as", original.tokenLimitParameter?.source)
                    }
                } header: {
                    Text(row.key.label)
                }
                Section("Price in dollars per million tokens") {
                    field("Fresh input", $inputPrice, original.inputPrice?.source)
                    field("Cached input", $cachedPrice, original.cachedInputPrice?.source)
                    field("Output", $outputPrice, original.outputPrice?.source)
                }
                Section {
                    Toggle(isOn: $tools) { labelled("Tool calls", original.tools?.source) }
                    Toggle(isOn: $parallel) { labelled("Parallel tool calls", original.parallelToolCalls?.source) }
                    Toggle(isOn: $vision) { labelled("Images", original.vision?.source) }
                    Toggle(isOn: $reasoning) { labelled("Reasoning", original.reasoning?.source) }
                } header: {
                    Text("What it can do")
                } footer: {
                    Text("A value you change here is marked as yours, and nothing the gateway learns replaces it. Forget My Edits hands each one back to what the provider, a probe or a response said.")
                        .settingsFootnote()
                }
            }
            .settingsForm()

            HStack {
                Button("Forget My Edits") {
                    onSave { profile in
                        profile.forgetOwnerEdit(\.contextWindow)
                        profile.forgetOwnerEdit(\.maxOutputTokens)
                        profile.forgetOwnerEdit(\.minimumOutputBudget)
                        profile.forgetOwnerEdit(\.inputPrice)
                        profile.forgetOwnerEdit(\.cachedInputPrice)
                        profile.forgetOwnerEdit(\.outputPrice)
                        profile.forgetOwnerEdit(\.tokenLimitParameter)
                        profile.forgetOwnerEdit(\.tools)
                        profile.forgetOwnerEdit(\.parallelToolCalls)
                        profile.forgetOwnerEdit(\.vision)
                        profile.forgetOwnerEdit(\.reasoning)
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") { onSave(apply) }.keyboardShortcut(.defaultAction)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 480, height: 600)
    }

    private func field(_ title: String, _ text: Binding<String>, _ source: GatewayFactSource?) -> some View {
        TextField(text: text, prompt: Text("Not known")) { labelled(title, source) }
    }

    private func labelled(_ title: String, _ source: GatewayFactSource?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
            if let source {
                Text(source == .owner ? "Set by you" : "From \(source.label)")
                    .font(Typo.caption)
                    .foregroundStyle(source == .owner ? Palette.accent : Palette.textTertiary)
            }
        }
    }

    private var apply: (inout GatewayModelProfile) -> Void {
        let date = Date()
        let original = original
        let wire = wire
        let edited = (
            window: GatewaySettingsWording.whole(window), output: GatewaySettingsWording.whole(output),
            floor: GatewaySettingsWording.whole(floor), input: GatewaySettingsWording.number(inputPrice),
            cached: GatewaySettingsWording.number(cachedPrice), out: GatewaySettingsWording.number(outputPrice),
            limit: GatewayTokenLimitParameter(rawValue: limitName), tools: tools, parallel: parallel, vision: vision,
            reasoning: reasoning
        )
        return { profile in
            if edited.window != original.contextWindow?.value { profile.set(\.contextWindow, edited.window, from: .owner, at: date) }
            if edited.output != original.maxOutputTokens?.value { profile.set(\.maxOutputTokens, edited.output, from: .owner, at: date) }
            if edited.floor != original.minimumOutputBudget?.value { profile.set(\.minimumOutputBudget, edited.floor, from: .owner, at: date) }
            if edited.input != original.inputPrice?.value { profile.set(\.inputPrice, edited.input, from: .owner, at: date) }
            if edited.cached != original.cachedInputPrice?.value { profile.set(\.cachedInputPrice, edited.cached, from: .owner, at: date) }
            if edited.out != original.outputPrice?.value { profile.set(\.outputPrice, edited.out, from: .owner, at: date) }
            if edited.limit != original.tokenLimitParameter?.value { profile.set(\.tokenLimitParameter, edited.limit, from: .owner, at: date) }
            if edited.tools != (original.tools?.value ?? true) { profile.set(\.tools, edited.tools, from: .owner, at: date) }
            if edited.parallel != (original.parallelToolCalls?.value ?? false) {
                profile.set(\.parallelToolCalls, edited.parallel, from: .owner, at: date)
            }
            if edited.vision != (original.vision?.value ?? false) { profile.set(\.vision, edited.vision, from: .owner, at: date) }
            if edited.reasoning != (original.reasoning?.value.isSupported ?? false) {
                let control = edited.reasoning
                    ? GatewayReasoningControl(parameter: original.reasoning?.value.parameter ?? GatewayReasoningControl.parameter(for: wire))
                    : .none
                profile.set(\.reasoning, control, from: .owner, at: date)
            }
        }
    }
}
