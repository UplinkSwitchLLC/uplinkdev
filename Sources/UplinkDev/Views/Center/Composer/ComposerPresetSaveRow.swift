import SwiftUI
import Core

struct ComposerPresetSaveRow: View {
    var matchedPreset: ModelPreset?
    var suggestedName: String
    var onSave: @MainActor (String) -> Void

    var body: some View {
        Group {
            if let matchedPreset {
                Text("Saved as preset \u{201C}\(matchedPreset.name)\u{201D}")
                    .font(Typo.label)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            } else {
                Button("Save as Preset\u{2026}") { onSave(suggestedName) }
                    .linkButton()
                    .font(Typo.label)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
        .padding(.vertical, Metrics.inset)
    }
}
