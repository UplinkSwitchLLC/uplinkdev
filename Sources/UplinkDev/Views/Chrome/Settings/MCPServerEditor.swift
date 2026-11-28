import SwiftUI
import Core

struct MCPServerEditor: View {
    let model: MCPHubModel
    var onSave: (MCPServerDraft, [EnvironmentRow]) -> Void
    var onCancel: () -> Void

    @State private var draft: MCPServerDraft
    @State private var rows: [EnvironmentRow]

    init(
        editing: MCPServerEditing,
        model: MCPHubModel,
        onSave: @escaping (MCPServerDraft, [EnvironmentRow]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.onSave = onSave
        self.onCancel = onCancel
        _draft = State(initialValue: editing.draft)
        _rows = State(initialValue: editing.rows)
    }

    private var built: MCPServerDefinition { model.server(draft, with: rows) }

    private var problems: [String] { model.problems(for: built) }

    private var valuesTitle: String { draft.kind == .stdio ? "Environment" : "Headers" }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Server") {
                    TextField("Name", text: $draft.name, prompt: Text("github"))
                    Picker("Transport", selection: $draft.kind) {
                        ForEach(MCPTransportKind.allCases, id: \.self) { kind in
                            Text(MCPHubWording.transportLabel(kind)).tag(kind)
                        }
                    }
                    if draft.kind == .stdio {
                        TextField("Command", text: $draft.command, prompt: Text("npx"))
                        TextField("Arguments", text: $draft.argumentsText, prompt: Text(MCPHubWording.argumentsHint))
                    } else {
                        TextField("Address", text: $draft.url, prompt: Text("https://example.com/mcp"))
                    }
                    Toggle("Use in every workspace", isOn: $draft.isEnabled)
                }

                Section(valuesTitle) {
                    ForEach($rows) { $row in
                        HStack(spacing: Metrics.spacingWide) {
                            TextField("Name", text: $row.name, prompt: Text(draft.kind == .stdio ? "API_KEY" : "Authorization"))
                                .labelsHidden()
                            if row.isSecret {
                                SecureField("Value", text: $row.value, prompt: Text(MCPHubWording.secretHint))
                                    .labelsHidden()
                            } else {
                                TextField("Value", text: $row.value, prompt: Text("value"))
                                    .labelsHidden()
                            }
                            Toggle("Secret", isOn: $row.isSecret)
                            Button {
                                rows.removeAll { $0.id == row.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove this value")
                        }
                    }
                    Button(draft.kind == .stdio ? "Add Variable" : "Add Header") {
                        rows.append(EnvironmentRow(name: "", value: "", isSecret: false))
                    }
                }

                Section {
                    HStack(spacing: Metrics.gutter) {
                        Button("Test") { Task { await model.test(draft, rows: rows) } }
                            .disabled(model.isTesting(draft.id) || !problems.isEmpty)
                        if model.isTesting(draft.id) {
                            ProgressView().controlSize(.small)
                            Text(MCPHubWording.testing).settingsFootnote()
                        } else if let answer = model.answer(for: draft.id) {
                            Text(answer.sentence)
                                .font(Typo.caption)
                                .foregroundStyle(answer.succeeded ? Palette.positive : Palette.warning)
                        }
                    }
                    if let skips = model.skips(for: built) {
                        Text(skips).settingsFootnote()
                    }
                }

                if !problems.isEmpty {
                    Section {
                        ForEach(problems, id: \.self) { problem in
                            Text(problem).settingsFootnote()
                        }
                    }
                }
            }
            .settingsForm()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(draft, rows) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!problems.isEmpty)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 560, height: 600)
    }
}
