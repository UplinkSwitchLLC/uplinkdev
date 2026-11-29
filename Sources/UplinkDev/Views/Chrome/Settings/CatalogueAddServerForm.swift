import AppKit
import SwiftUI
import Core

struct CatalogueAddServerForm: View {
    let model: CatalogueModel
    let server: CatalogueServer
    var workspace: Workspace?
    var onCancel: () -> Void
    var onAdded: () -> Void

    @State private var values: [String: String]
    @State private var everywhere = true
    @State private var here = true

    init(
        model: CatalogueModel, server: CatalogueServer, workspace: Workspace?, values: [String: String]? = nil,
        onCancel: @escaping () -> Void, onAdded: @escaping () -> Void
    ) {
        self.model = model
        self.server = server
        self.workspace = workspace
        self.onCancel = onCancel
        self.onAdded = onAdded
        _values = State(initialValue: values ?? model.suggested(for: server))
    }

    private var problems: [String] { model.problems(for: server, values: values) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Text(server.purpose).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                        if server.launch.remoteURL != nil {
                            Label(CatalogueWording.remoteNotice, systemImage: "globe")
                                .font(Typo.caption)
                                .foregroundStyle(Palette.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(CatalogueWording.launchNotice).settingsFootnote()
                        }
                        Text(server.launch.shown)
                            .font(Typo.codeSmall)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let note = server.note { Text(note).settingsFootnote() }
                    Link(server.homepage, destination: URL(string: server.homepage) ?? URL(filePath: "/"))
                        .font(Typo.caption)
                } header: {
                    Text("\(CatalogueWording.addTitle) \(server.name)")
                }

                Section {
                    if server.inputs.isEmpty {
                        Text(CatalogueWording.noInputs).settingsFootnote()
                    }
                    ForEach(server.inputs, id: \.name) { input in
                        field(input)
                    }
                } footer: {
                    if server.inputs.contains(where: \.isSecret) {
                        Text(CatalogueWording.secretFooter).settingsFootnote()
                    }
                }

                Section {
                    Toggle(CatalogueWording.useEverywhere, isOn: $everywhere)
                    if !everywhere, let workspace {
                        Toggle("\(CatalogueWording.useHere), \(workspace.name)", isOn: $here)
                    }
                    Text(CatalogueWording.suits(server.suits)).settingsFootnote()
                }

                if !problems.isEmpty {
                    Section {
                        ForEach(problems, id: \.self) { Text($0).settingsFootnote() }
                    }
                }
            }
            .settingsForm()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(CatalogueWording.saveAdd) {
                    model.add(server, values: values, everywhere: everywhere, workspace: here ? workspace?.id : nil)
                    onAdded()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!problems.isEmpty)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 640, height: 640)
    }

    private func binding(_ input: CatalogueInput) -> Binding<String> {
        Binding(get: { values[input.name] ?? "" }, set: { values[input.name] = $0 })
    }

    @ViewBuilder
    private func field(_ input: CatalogueInput) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacingTight) {
            HStack(spacing: Metrics.spacing) {
                if input.isSecret {
                    SecureField(input.label, text: binding(input), prompt: Text(input.placeholder))
                } else {
                    TextField(input.label, text: binding(input), prompt: Text(input.placeholder))
                }
                if input.kind == .folder || input.kind == .file {
                    Button(CatalogueWording.choose) { choose(input) }
                }
            }
            Text(input.help + (input.isRequired ? "" : " Optional.") + " Passed as \(input.passingLabel).")
                .settingsFootnote()
        }
    }

    private func choose(_ input: CatalogueInput) {
        Task {
            let panel = NSOpenPanel()
            panel.canChooseFiles = input.kind == .file
            panel.canChooseDirectories = input.kind == .folder
            panel.allowsMultipleSelection = false
            panel.prompt = "Choose"
            panel.message = input.help
            guard await panel.present() == .OK, let url = panel.url else { return }
            values[input.name] = url.path
        }
    }
}
