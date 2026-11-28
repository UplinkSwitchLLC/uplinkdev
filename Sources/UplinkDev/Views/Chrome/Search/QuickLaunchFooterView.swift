import SwiftUI
import Core

struct QuickLaunchFooterView: View {
    var footer: QuickLaunchFooter

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
            if let sentence = footer.sentence {
                Label(sentence, systemImage: footer.problems.isEmpty ? "play.fill" : "nosign")
                    .font(Typo.label)
                    .searchPanelInk(SearchPanelRowInk.title(isEnabled: footer.problems.isEmpty))
                    .lineLimit(2)
            }
            ForEach(footer.problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(footer.notes, id: \.self) { note in
                Text(note)
                    .font(Typo.caption)
                    .searchPanelInk(SearchPanelRowInk.detail())
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Metrics.inset)
        .padding(.vertical, Metrics.spacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Hairline() }
        .accessibilityElement(children: .combine)
    }
}
