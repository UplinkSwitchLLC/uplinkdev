import SwiftUI
import Core

struct FleetActions {
    var open: @MainActor (FleetRow) -> Void = { _ in }
    var review: @MainActor (FleetRow) -> Void = { _ in }
    var archive: @MainActor (FleetRow) -> Void = { _ in }
    var createPullRequest: @MainActor (FleetRow, String, String) async -> String? = { _, _, _ in nil }
    var visualChecks: @MainActor (FleetRow) async -> String? = { _ in nil }
    var markSeen: @MainActor () -> Void = {}
    var add: @MainActor (QueuedTask) async -> String? = { _ in nil }
    var cancel: @MainActor (QueuedTaskID) -> Void = { _ in }
    var requeue: @MainActor (QueuedTaskID) -> Void = { _ in }
    var remove: @MainActor (QueuedTaskID) -> Void = { _ in }
    var move: @MainActor (QueuedTaskID, Int) -> Void = { _, _ in }
    var update: @MainActor (QueueSettings) -> Void = { _ in }
    var resume: @MainActor () -> Void = {}
    var answer: @MainActor (DecisionID, String?, String?) -> Void = { _, _, _ in }
    var openChat: @MainActor (WorkspaceID, SessionID) -> Void = { _, _ in }
}

struct FleetScreen: View {
    let snapshot: QueueSnapshot
    let rows: [FleetRow]
    let totals: FleetTotals
    let sinceLine: String
    let projects: [Repo]
    let presets: [ModelPreset]
    let lidSentence: String
    let decisions: FleetDecisions
    let actions: FleetActions
    var upcoming: [(Automation, Date)] = []
    @Binding var part: FleetPart

    var body: some View {
        Group {
            switch part {
            case .briefing:
                FleetBriefingList(rows: rows, totals: totals, sinceLine: sinceLine, actions: actions)
            case .queue:
                FleetQueueList(
                    snapshot: snapshot, projects: projects, presets: presets, lidSentence: lidSentence, actions: actions,
                    upcoming: upcoming
                )
            case .decisions:
                FleetDecisionList(decisions: decisions, actions: actions)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $part) {
                    ForEach(FleetPart.allCases) { choice in
                        Text(choice.title(decisions: decisions.cards.count)).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
    }
}

enum FleetPart: String, CaseIterable, Identifiable {
    case briefing
    case queue
    case decisions

    var id: String { rawValue }

    func title(decisions count: Int) -> String {
        switch self {
        case .briefing: FleetBriefing.briefingTitle
        case .queue: FleetBriefing.queueTitle
        case .decisions: count == 0 ? DecisionCardReading.sectionTitle : "\(DecisionCardReading.sectionTitle) (\(count))"
        }
    }
}
