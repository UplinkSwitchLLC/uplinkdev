import AppKit
import SwiftUI
import Core

struct WorkspaceLinksSheetHost: ViewModifier {
    @Environment(AppModel.self) private var app

    @Bindable private var model = WorkspaceLinksModel.shared

    func body(content: Content) -> some View {
        content
            .task(id: app.store == nil) { await model.start(app) }
            .sheet(item: $model.sheet) { request in
                WorkspaceLinksSheet(workspace: request.workspace)
            }
    }
}

struct WorkspaceLinksSheet: View {
    let workspace: Workspace

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var isSaving = false

    private var model: WorkspaceLinksModel { .shared }

    var body: some View {
        WorkspaceLinksRows(
            workspace: workspace.name,
            references: model.references(for: workspace),
            draft: $draft,
            notice: model.notice,
            isSaving: isSaving,
            onAdd: add,
            onOpen: { NSWorkspace.shared.open($0) },
            onRemove: { reference in Task { await model.remove(reference, from: workspace) } },
            onDone: { dismiss() }
        )
    }

    private func add() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            if await model.add(text, to: workspace) { draft = "" }
            isSaving = false
        }
    }
}

struct WorkspaceLinksRows: View {
    var workspace: String
    var references: [WorkspaceReference]
    @Binding var draft: String
    var notice: String?
    var isSaving: Bool
    var onAdd: () -> Void
    var onOpen: (URL) -> Void
    var onRemove: (WorkspaceReference) -> Void
    var onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if references.isEmpty {
                        Text("Nothing is linked yet. Paste an issue, a pull or merge request, or a key such as KAN-641.")
                            .settingsFootnote()
                    }
                    ForEach(references, id: \.self) { reference in
                        WorkspaceLinkRow(reference: reference, onOpen: onOpen, onRemove: { onRemove(reference) })
                    }
                } header: {
                    Text("Links for \(workspace)")
                }
                Section {
                    HStack {
                        TextField("Link or key", text: $draft, prompt: Text("https://… or KAN-641"))
                            .labelsHidden()
                            .onSubmit(onAdd)
                        Button("Add", action: onAdd)
                            .disabled(isSaving || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } footer: {
                    if let notice {
                        Text(notice).settingsFootnote()
                    }
                }
            }
            .settingsForm()
            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(Metrics.gutter)
        }
        .frame(minWidth: 520, minHeight: 420)
    }
}

private struct WorkspaceLinkRow: View {
    var reference: WorkspaceReference
    var onOpen: (URL) -> Void
    var onRemove: () -> Void

    var body: some View {
        HStack(spacing: Metrics.spacingSmall) {
            Image(systemName: symbol)
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Metrics.spacingHair) {
                if let link = reference.link {
                    Button(reference.label) { onOpen(link) }
                        .linkButton()
                        .help(link.absoluteString)
                } else {
                    Text(reference.label)
                }
                Text(caption)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            if reference.addedBy != .branch {
                Button("Remove", systemImage: "minus.circle", action: onRemove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Remove this link")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        let source = switch reference.addedBy {
        case .owner: "added by you"
        case .agent: "added by an agent"
        case .branch: "from the branch name"
        }
        return "\(reference.provider.displayName) \(reference.kind.noun), \(source)"
    }

    private var symbol: String {
        switch reference.kind {
        case .issue: "smallcircle.filled.circle"
        case .pullRequest, .mergeRequest: "arrow.triangle.pull"
        }
    }
}
