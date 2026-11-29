import Core
import SwiftUI

struct NativeNoticeRowView: View {
    var notice: NativeNotice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: TranscriptLayout.glyphGap) {
            TranscriptGlyph(symbol: symbol, tint: notice.isWarning ? Palette.warning : Palette.textTertiary)

            Text("Agent")
                .font(Typo.label)
                .foregroundStyle(Palette.textSecondary)
                .transcriptLabelColumn("Agent", font: Typo.label)

            Text(notice.message)
                .font(Typo.label)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(3)
                .textSelection(.enabled)

            Spacer(minLength: 0)
        }
        .transcriptRowFrame()
    }

    private var symbol: String {
        switch notice.subject {
        case .servers: "powerplug"
        case .retry: "arrow.clockwise"
        case .context: "gauge.with.dots.needle.67percent"
        }
    }
}
