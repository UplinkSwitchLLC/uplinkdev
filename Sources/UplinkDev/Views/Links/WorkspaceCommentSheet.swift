import SwiftUI
import Core

struct WorkspaceCommentSheetHost: ViewModifier {
    @Environment(AppModel.self) private var app

    @Bindable private var model = WorkspaceCommentsModel.shared

    func body(content: Content) -> some View {
        content
            .task(id: app.store == nil) { await model.start(app) }
            .sheet(item: $model.sheet) { request in
                WorkspaceCommentSheet(workspace: request.workspace)
            }
    }
}

struct WorkspaceCommentSheet: View {
    let workspace: Workspace

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var trouble: String?
    @State private var isSaving = false

    var body: some View {
        WorkspaceCommentFields(
            workspace: workspace.name,
            current: WorkspaceCommentsModel.shared.comment(for: workspace.id),
            draft: $draft,
            trouble: trouble,
            isSaving: isSaving,
            onSave: save,
            onClear: { draft = ""; save() },
            onCancel: { dismiss() }
        )
        .onAppear { draft = WorkspaceCommentsModel.shared.comment(for: workspace.id)?.text ?? "" }
    }

    private func save() {
        isSaving = true
        Task {
            trouble = await WorkspaceCommentsModel.shared.save(draft, for: workspace)
            isSaving = false
            if trouble == nil { dismiss() }
        }
    }
}

struct WorkspaceCommentFields: View {
    let workspace: String
    let current: WorkspaceComment?
    @Binding var draft: String
    let trouble: String?
    let isSaving: Bool
    let onSave: () -> Void
    let onClear: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing) {
            Text("Comment on \(workspace)")
                .font(Typo.bodyEmphasis)

            TextField("Where this work stands, in a few words", text: $draft)
                .textFieldStyle(.roundedBorder)
                .onSubmit(onSave)

            Text(caption)
                .settingsFootnote()

            HStack {
                if current != nil {
                    Button("Clear", role: .destructive, action: onClear)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: onSave)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving)
            }
        }
        .padding(Metrics.gutter * 2)
        .frame(width: 440)
    }

    private var caption: String {
        if let trouble { return trouble }
        let count = "\(WorkspaceComment.cleaned(draft).count) of \(WorkspaceComment.maximumLength) characters."
        guard let current else { return "Shown with the workspace in the sidebar and to agents. " + count }
        let who = current.by == .owner ? "you" : "an agent"
        return "Set by \(who) \(current.age). " + count
    }
}
