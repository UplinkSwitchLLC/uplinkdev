import Core
import SwiftUI

struct DecisionCard: View {
    let reading: DecisionCardReading
    var isAnswering = false
    var trouble: String?
    var showsOrigin = true
    var onAnswer: (_ option: String?, _ text: String?) -> Void
    var onOpen: (() -> Void)?

    @State private var text = ""

    private var note: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            header
            Text(reading.question)
                .font(Typo.bodyEmphasis)
                .foregroundStyle(Palette.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = reading.detail {
                Text(detail)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ChipFlow(spacing: Metrics.spacing, lineSpacing: Metrics.spacing) {
                ForEach(reading.choices) { choice in
                    Button {
                        onAnswer(choice.answer, reading.allowsText ? note : nil)
                    } label: {
                        Text(choice.label).lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .help(choice.description ?? choice.label)
                    .accessibilityLabel("Option \(choice.number), \(choice.label)")
                }
            }
            if reading.allowsText {
                HStack(spacing: Metrics.spacing) {
                    TextField(
                        DecisionCardReading.textPlaceholder, text: $text,
                        prompt: Text(DecisionCardReading.textPlaceholder), axis: .vertical
                    )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                    Button(DecisionCardReading.sendTitle) { onAnswer(nil, note) }
                        .disabled(note == nil)
                }
            }
            if let trouble {
                Text(trouble)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .disabled(isAnswering)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(reading.accessibilityLabel)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.spacing) {
            Label(DecisionCardReading.cardTitle, systemImage: "signpost.right.and.left")
                .font(Typo.captionEmphasis)
                .foregroundStyle(Palette.warning)
            if showsOrigin {
                if let onOpen {
                    Button(reading.origin, action: onOpen)
                        .linkButton()
                        .font(Typo.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(reading.origin)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: Metrics.spacing)
            Text([reading.age, reading.expiry].compactMap { $0 }.joined(separator: " \u{00B7} "))
                .font(Typo.caption)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
            if isAnswering { ProgressView().controlSize(.mini) }
        }
    }
}

struct DecisionCardStack: View {
    let sessionID: SessionID

    private var decisions: DecisionModel { DecisionModel.shared }

    var body: some View {
        let cards = decisions.cards(in: sessionID)
        if !cards.isEmpty {
            VStack(spacing: Metrics.spacing) {
                ForEach(cards) { reading in
                    DecisionCard(
                        reading: reading,
                        isAnswering: decisions.answering.contains(reading.id),
                        trouble: decisions.trouble[reading.id],
                        showsOrigin: false
                    ) { option, text in
                        decisions.answer(reading.id, option: option, text: text)
                    }
                    .padding(Metrics.inset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Metrics.cornerLarge))
                }
            }
            .padding(.horizontal, ComposerLayout.horizontalInset)
        }
    }
}
