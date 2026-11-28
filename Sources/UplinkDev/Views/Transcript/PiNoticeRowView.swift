import Core
import SwiftUI

struct PiNoticeRowView: View {
    var notice: PiNotice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: TranscriptLayout.glyphGap) {
            TranscriptGlyph(symbol: "circle.dotted.circle", tint: notice.level == "info" ? Palette.textTertiary : Palette.warning)

            Text("Pi")
                .font(Typo.label)
                .foregroundStyle(Palette.textSecondary)
                .transcriptLabelColumn("Pi", font: Typo.label)

            Text(notice.sentence)
                .font(Typo.label)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(3)

            Spacer(minLength: 0)
        }
        .transcriptRowFrame()
    }
}
