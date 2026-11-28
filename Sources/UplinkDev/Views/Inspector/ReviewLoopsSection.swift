import SwiftUI
import Core

struct ReviewLoopsSection: View {
    let workspaceID: WorkspaceID

    private var reviews: ReviewPassModel { ReviewPassModel.shared }

    var body: some View {
        let rows = reviews.rows(for: workspaceID)
        if !rows.isEmpty {
            ReviewLoopListBody(rows: rows) { reviews.stop($0) }
        }
    }
}

struct ReviewLoopListBody: View {
    var rows: [ReviewLoopRow]
    var onStop: @MainActor (ReviewLoopID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Reviews")
                .font(Typo.label)
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, InspectorLayout.inset)
                .padding(.top, Metrics.spacing)
                .padding(.bottom, Metrics.spacingSmall)

            ForEach(rows) { row in
                ReviewLoopRowView(row: row) { onStop(row.id) }
                if row.id != rows.last?.id { Hairline().padding(.leading, InspectorLayout.inset) }
            }
            Hairline().padding(.top, Metrics.spacingSmall)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReviewLoopRowView: View {
    var row: ReviewLoopRow
    var onStop: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.spacingWide) {
            VStack(alignment: .leading, spacing: InspectorLayout.tight) {
                Text(row.title)
                    .font(Typo.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(row.state)
                    .font(Typo.caption)
                    .foregroundStyle(row.isFinished ? Palette.textSecondary : Palette.accent)
                    .fixedSize(horizontal: false, vertical: true)
                Text(row.parties)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(2)
                ForEach(row.findings) { finding in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(finding.mark)
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(finding.title)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.textPrimary)
                            .lineLimit(2)
                    }
                    .help(finding.path)
                    .padding(.top, InspectorLayout.tight)
                }
                if let note = row.note {
                    Text(note)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)

            if row.canStop {
                Button("Stop", role: .destructive, action: onStop)
                    .controlSize(.small)
                    .help("Stop this review loop. Nothing more is sent to either agent.")
            }
        }
        .padding(.horizontal, InspectorLayout.inset)
        .padding(.vertical, Metrics.spacingSmall)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(row.title))
        .accessibilityValue(Text(row.state))
    }
}
