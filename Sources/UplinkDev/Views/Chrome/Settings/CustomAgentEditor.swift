import SwiftUI
import Core

struct CustomAgentDraft: Identifiable {
    let id = UUID()
    var agent: CustomAgent
}

struct CustomAgentEditor: View {
    let model: CustomAgentsModel
    var onSave: (CustomAgent, [EnvironmentRow]) -> Void
    var onCancel: () -> Void

    @State private var agent: CustomAgent
    @State private var rows: [EnvironmentRow]
    @State private var arguments: String
    @State private var approveArguments: String

    init(
        draft: CustomAgentDraft,
        model: CustomAgentsModel,
        onSave: @escaping (CustomAgent, [EnvironmentRow]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.model = model
        self.onSave = onSave
        self.onCancel = onCancel
        _agent = State(initialValue: draft.agent)
        _rows = State(initialValue: CustomAgentsModel.rows(of: draft.agent))
        _arguments = State(initialValue: CustomAgentWording.text(of: draft.agent.arguments))
        _approveArguments = State(initialValue: CustomAgentWording.text(of: draft.agent.approveEverythingArguments))
    }

    private var built: CustomAgent {
        var filled = model.agent(agent, with: rows)
        filled.arguments = CustomAgentWording.arguments(from: arguments)
        filled.approveEverythingArguments = CustomAgentWording.arguments(from: approveArguments)
        return filled
    }

    private var problems: [String] { model.problems(for: built) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Templates") {
                    HStack(spacing: Metrics.spacing) {
                        ForEach(CustomAgent.templates) { template in
                            Button(template.label) { apply(template) }
                        }
                    }
                }

                Section("Agent") {
                    TextField("Name", text: $agent.name, prompt: Text("Gemini"))
                    TextField("Executable", text: $agent.executable, prompt: Text("gemini"))
                    TextField("Arguments", text: $arguments, prompt: Text(CustomAgentWording.argumentsHint))
                    TextField("Approve everything", text: $approveArguments, prompt: Text("--yolo"))
                    Picker("Model", selection: mechanismBinding) {
                        Text(CustomAgentWording.mechanismLabel(.none)).tag(0)
                        Text(CustomAgentWording.mechanismLabel(.configOption)).tag(1)
                        Text(CustomAgentWording.mechanismLabel(.flag(""))).tag(2)
                    }
                    if case .flag = agent.modelMechanism {
                        TextField("Model flag", text: flagBinding, prompt: Text("--model"))
                    }
                }

                Section("Environment") {
                    ForEach($rows) { $row in
                        HStack(spacing: Metrics.spacingWide) {
                            TextField("Name", text: $row.name, prompt: Text("API_KEY"))
                                .labelsHidden()
                            if row.isSecret {
                                SecureField("Value", text: $row.value, prompt: Text(CustomAgentWording.secretHint))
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
                            .accessibilityLabel("Remove this variable")
                        }
                    }
                    Button("Add Variable") { rows.append(EnvironmentRow(name: "", value: "", isSecret: false)) }
                }

                Section {
                    TextField("Inline configuration variable", text: optional(\.gatewayVariable), prompt: Text("OPENCODE_CONFIG_CONTENT"))
                    TextField("Base URL variable", text: optional(\.gatewayBaseURLVariable), prompt: Text("OPENAI_BASE_URL"))
                    TextField("Key variable", text: optional(\.gatewayTokenVariable), prompt: Text("OPENAI_API_KEY"))
                } header: {
                    Text("Gateway")
                } footer: {
                    Text(CustomAgentWording.gatewayHint).settingsFootnote()
                }

                Section {
                    HStack(spacing: Metrics.gutter) {
                        Button("Test") { Task { await model.test(built, rows: rows) } }
                            .disabled(model.isTesting(built))
                        if model.isTesting(built) {
                            ProgressView().controlSize(.small)
                            Text(CustomAgentWording.testing).settingsFootnote()
                        } else if let answer = model.answer(for: built) {
                            Text(answer.sentence)
                                .font(Typo.caption)
                                .foregroundStyle(answer.succeeded ? Palette.positive : Palette.warning)
                        }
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
                Button("Save") { onSave(built, rows) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!problems.isEmpty)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 560, height: 620)
    }

    private func apply(_ template: CustomAgent.Template) {
        agent = template.applied(to: agent)
        arguments = CustomAgentWording.text(of: agent.arguments)
        approveArguments = CustomAgentWording.text(of: agent.approveEverythingArguments)
    }

    private var mechanismBinding: Binding<Int> {
        Binding(
            get: {
                switch agent.modelMechanism {
                case .none: 0
                case .configOption: 1
                case .flag: 2
                }
            },
            set: { index in
                switch index {
                case 0: agent.modelMechanism = .none
                case 1: agent.modelMechanism = .configOption
                default: agent.modelMechanism = .flag("--model")
                }
            }
        )
    }

    private var flagBinding: Binding<String> {
        Binding(
            get: {
                if case .flag(let flag) = agent.modelMechanism { return flag }
                return ""
            },
            set: { agent.modelMechanism = .flag($0) }
        )
    }

    private func optional(_ path: WritableKeyPath<CustomAgent, String?>) -> Binding<String> {
        Binding(
            get: { agent[keyPath: path] ?? "" },
            set: { agent[keyPath: path] = $0.isEmpty ? nil : $0 }
        )
    }
}
