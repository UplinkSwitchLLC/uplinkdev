import SwiftUI
import Core

struct SearchPanelPresetRow: View {
    var hit: SearchPanelPresetHit
    var isSelected: Bool
    var onPick: @MainActor () -> Void
    var onHover: @MainActor () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: Metrics.spacingWide) {
                Image(systemName: "play.square.stack")
                    .font(Typo.labelEmphasis)
                    .searchPanelInk(SearchPanelRowInk.detail())
                    .frame(width: Metrics.repoIcon, height: Metrics.repoIcon)

                VStack(alignment: .leading, spacing: SearchPanelRowMetrics.lineGap) {
                    HStack(spacing: Metrics.spacing) {
                        Text(hit.preset.name)
                            .font(Typo.bodyEmphasis)
                            .searchPanelInk(SearchPanelRowInk.title(isEnabled: true))
                            .lineLimit(1)
                        if hit.isDefault {
                            Chip(text: "Default")
                        }
                    }
                    Text(LaunchPresetLabels.summary(of: hit.preset))
                        .font(Typo.caption)
                        .searchPanelInk(SearchPanelRowInk.detail())
                        .lineLimit(1)
                }

                Spacer(minLength: Metrics.spacingWide)
            }
            .searchPanelRowPadding()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Launch the preset \(hit.preset.name)")
        .searchPanelRowPlate(isSelected: isSelected, isHovered: isHovered)
        .onHoverChange { hovering in
            isHovered = hovering
            if hovering { onHover() }
        }
    }
}
