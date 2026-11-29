import Foundation

public enum AutomationSkip: String, Sendable, Hashable, Codable {
    case missed
    case disabled
    case projectGone
    case projectHidden

    public var sentence: String {
        switch self {
        case .missed: "Skipped: the Mac was asleep or UplinkDev was closed for longer than the grace."
        case .disabled: "Skipped: the automation is switched off."
        case .projectGone: "Skipped: its project is no longer in UplinkDev."
        case .projectHidden: "Skipped: its project is hidden."
        }
    }
}

public enum AutomationRunOutcome: Sendable, Hashable, Codable {
    case queued(QueuedTaskID)
    case skipped(AutomationSkip)
    case failed(String)

    public var sentence: String {
        switch self {
        case .queued(let task): "Added to the queue as task \(task.rawValue)."
        case .skipped(let skip): skip.sentence
        case .failed(let reason): "Failed: \(reason)"
        }
    }

    public var name: String {
        switch self {
        case .queued: "queued"
        case .skipped(let skip): skip == .missed ? "missed" : "skipped"
        case .failed: "failed"
        }
    }
}

public struct AutomationRun: Sendable, Hashable, Codable, Identifiable {
    public var id: AutomationRunID
    public var automationID: AutomationID
    public var occurrence: Date
    public var decidedAt: Date
    public var outcome: AutomationRunOutcome

    public init(
        id: AutomationRunID = .new(), automationID: AutomationID, occurrence: Date, decidedAt: Date,
        outcome: AutomationRunOutcome
    ) {
        self.id = id
        self.automationID = automationID
        self.occurrence = occurrence
        self.decidedAt = decidedAt
        self.outcome = outcome
    }
}
