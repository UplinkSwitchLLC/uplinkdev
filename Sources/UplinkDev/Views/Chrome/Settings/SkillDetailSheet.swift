import SwiftUI
import Core

struct SkillDetailSheet: View {
    var row: SkillLibraryRow
    var documentation: SlashCommandIndex.Documentation?
    var onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text(row.kind == .plugin ? row.name : "/" + row.name)
                    .font(Typo.code)
                Text(SkillsWording.kindLabel(row))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                Text(SkillLibrary.harnessLine(row.harnesses))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.accent)
                Text(row.path)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .padding(Metrics.gutter)

            Divider()

            ScrollView {
                Text(SkillsWording.documentText(documentation, fallback: row.detail))
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(Metrics.gutter)
            }

            Divider()

            HStack {
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
            .padding(Metrics.gutter)
        }
        .frame(width: 620, height: 560)
        .background(Palette.surface)
    }
}
