import Core
import SwiftUI

struct FleetDecisions {
    var cards: [DecisionCardReading] = []
    var answering: Set<DecisionID> = []
    var trouble: [DecisionID: String] = [:]
}

struct FleetDecisionList: View {
    let decisions: FleetDecisions
    let actions: FleetActions

    var body: some View {
        Form {
            Section {
                if decisions.cards.isEmpty {
                    Text(DecisionCardReading.emptySentence)
                        .font(Typo.body)
                        .foregroundStyle(Palette.textSecondary)
                }
                ForEach(decisions.cards) { reading in
                    DecisionCard(
                        reading: reading,
                        isAnswering: decisions.answering.contains(reading.id),
                        trouble: decisions.trouble[reading.id],
                        onAnswer: { option, text in actions.answer(reading.id, option, text) },
                        onOpen: { actions.openChat(reading.workspaceID, reading.sessionID) }
                    )
                    .padding(.vertical, Metrics.spacingSmall)
                }
            } header: {
                Text(DecisionCardReading.sectionTitle)
            }
        }
        .settingsForm()
    }
}
