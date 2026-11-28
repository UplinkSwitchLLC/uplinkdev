import Core
import SwiftUI

struct VisualChecksView: View {
    let workspace: Workspace

    @State private var confirmingAttach = false

    private var model: VisualCheckModel { .shared }

    var body: some View {
        let forge = model.forges[workspace.id] ?? .other
        VisualChecksBody(
            rows: model.rows(for: workspace.id),
            worktree: workspace.path,
            forge: forge,
            busy: model.busy,
            isUploading: model.uploading.contains(workspace.id),
            onCapture: { check, phase in Task { await model.capture(check, phase: phase, in: workspace) } },
            onDelete: { check in Task { await model.delete(check, in: workspace) } },
            onOpen: { check, viewing in model.open(check, in: workspace, at: viewing) },
            onCopy: { model.copyReport(for: workspace) },
            onAttach: { confirmingAttach = true }
        )
        .task(id: workspace.id) { await model.refresh(workspace) }
        .confirmationDialog(
            "Upload these pictures to GitLab?",
            isPresented: $confirmingAttach,
            titleVisibility: .visible
        ) {
            Button("Upload and Copy Report") { Task { await model.attach(for: workspace) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(VisualCheckUpload.confirmation(count: model.uploadCount(for: workspace), forge: forge) ?? "")
        }
    }
}

struct VisualChecksBody: View {
    var rows: [VisualCheckRowState]
    var worktree: String
    var forge: VisualCheckForge
    var busy: Set<VisualCheckID>
    var isUploading: Bool
    var onCapture: @MainActor (VisualCheck, VisualCheckPhase) -> Void
    var onDelete: @MainActor (VisualCheck) -> Void
    var onOpen: @MainActor (VisualCheck, VisualCheckViewing) -> Void
    var onCopy: @MainActor () -> Void
    var onAttach: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if rows.isEmpty {
                ContentUnavailableView(
                    "No visual checks",
                    systemImage: InspectorTab.visual.symbol,
                    description: Text(VisualCheckWording.tabEmpty)
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            VisualCheckRow(
                                row: row,
                                worktree: worktree,
                                isBusy: busy.contains(row.id),
                                onCapture: { onCapture(row.check, $0) },
                                onDelete: { onDelete(row.check) },
                                onOpen: { onOpen(row.check, $0) }
                            )
                            Hairline()
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack(spacing: Metrics.spacingWide) {
            Text(rows.count == 1 ? "1 check" : "\(rows.count) checks")
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 0)
            if forge.uploadsPictures {
                Button("Attach to Merge Request\u{2026}", action: onAttach)
                    .buttonStyle(.bordered)
                    .font(Typo.caption)
                    .disabled(rows.isEmpty || isUploading)
                    .help("Upload the pictures to GitLab and copy the report with their links")
            }
            Button("Copy Report", action: onCopy)
                .buttonStyle(.bordered)
                .font(Typo.caption)
                .disabled(rows.isEmpty)
                .help("Copy the visual checks as Markdown for a \(forge.pullRequestNoun) description")
        }
        .padding(.horizontal, InspectorLayout.inset)
        .padding(.vertical, Metrics.spacingSmall)
    }
}
