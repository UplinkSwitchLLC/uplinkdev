import Core
import SwiftUI

struct VisualCheckRow: View {
    let row: VisualCheckRowState
    let worktree: String
    let isBusy: Bool
    var onCapture: @MainActor (VisualCheckPhase) -> Void
    var onDelete: @MainActor () -> Void
    var onOpen: @MainActor (VisualCheckViewing) -> Void

    private var check: VisualCheck { row.check }

    private var verdict: VisualCheckVerdict {
        row.comparison?.verdict ?? VisualCheckVerdict.missing(in: check) ?? .missing([])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing) {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.spacing) {
                Text(check.name)
                    .font(Typo.labelEmphasis)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: Metrics.spacing)
                if isBusy {
                    ProgressView().controlSize(.small)
                }
                Menu {
                    Button("Capture Before") { onCapture(.before) }
                    Button("Capture After") { onCapture(.after) }
                    Divider()
                    Button("Delete Check", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .help("More for this check")
                .accessibilityLabel("More for \(check.name)")
            }
            Text(check.subject.label)
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(alignment: .top, spacing: Metrics.spacing) {
                thumbnail(.before, path: check.before.map { VisualCheckShelf.path(of: $0.file, worktree: worktree) })
                thumbnail(.after, path: check.after.map { VisualCheckShelf.path(of: $0.file, worktree: worktree) })
                thumbnail(.diff, path: row.comparison?.diffPath)
            }
            HStack(alignment: .firstTextBaseline, spacing: Metrics.spacing) {
                Circle()
                    .fill(tint)
                    .frame(width: Metrics.dot, height: Metrics.dot)
                    .accessibilityHidden(true)
                Text(verdict.sentence)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Metrics.spacing) {
                Button("Capture Before") { onCapture(.before) }
                Button("Capture After") { onCapture(.after) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(Typo.caption)
            .disabled(isBusy)
        }
        .padding(.horizontal, InspectorLayout.inset)
        .padding(.vertical, Metrics.spacingWide)
        .contextMenu {
            Button("Delete Check", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .contain)
    }

    private var tint: Color {
        switch verdict {
        case .unchanged: Palette.positive
        case .changed, .sizeChanged: Palette.warning
        case .missing: Palette.textTertiary
        }
    }

    private func thumbnail(_ viewing: VisualCheckViewing, path: String?) -> some View {
        VStack(spacing: Metrics.spacingSmall) {
            Button {
                onOpen(viewing)
            } label: {
                VisualCheckPictureFrame(path: path, placeholder: "No \(viewing.title.lowercased())")
                    .aspectRatio(4 / 3, contentMode: .fit)
            }
            .buttonStyle(.plain)
            .disabled(path == nil)
            .help(path == nil ? "" : "Open the \(viewing.title.lowercased()) picture full size")
            Text(viewing.title)
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}
