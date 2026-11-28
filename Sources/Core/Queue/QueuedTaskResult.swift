import Foundation

public struct QueueAttempt: Sendable, Hashable, Codable {
    public var number: Int
    public var startedAt: Date
    public var endedAt: Date?
    public var exitStatus: Int32?
    public var timedOut: Bool
    public var failure: String?
    public var outputTail: String
    public var seconds: Double

    public init(
        number: Int, startedAt: Date, endedAt: Date? = nil, exitStatus: Int32? = nil, timedOut: Bool = false,
        failure: String? = nil, outputTail: String = "", seconds: Double = 0
    ) {
        self.number = number
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.exitStatus = exitStatus
        self.timedOut = timedOut
        self.failure = failure
        self.outputTail = outputTail
        self.seconds = seconds
    }

    public var passed: Bool { exitStatus == 0 && !timedOut && failure == nil }

    public static let tailLines = 40

    public static func of(_ outcome: WorkspaceRunOutcome, number: Int, startedAt: Date, endedAt: Date) -> QueueAttempt {
        let tail = CheckFailureHandoff.clean(outcome.output).suffix(tailLines).joined(separator: "\n")
        var attempt = QueueAttempt(
            number: number, startedAt: startedAt, endedAt: endedAt, outputTail: tail, seconds: outcome.seconds
        )
        switch outcome.ending {
        case .exited(let status): attempt.exitStatus = status
        case .timedOut: attempt.timedOut = true
        case .failed(let reason): attempt.failure = reason
        }
        return attempt
    }
}

public struct QueueDiffStat: Sendable, Hashable, Codable {
    public var files: Int
    public var additions: Int
    public var deletions: Int

    public init(files: Int, additions: Int, deletions: Int) {
        self.files = files
        self.additions = additions
        self.deletions = deletions
    }

    public var lines: Int { additions + deletions }
}

public struct QueueReviewRecord: Sendable, Hashable, Codable {
    public var loopID: ReviewLoopID?
    public var rounds: Int
    public var clean: Bool?
    public var openFindings: Int
    public var sentence: String?

    public init(loopID: ReviewLoopID? = nil, rounds: Int = 0, clean: Bool? = nil, openFindings: Int = 0, sentence: String? = nil) {
        self.loopID = loopID
        self.rounds = rounds
        self.clean = clean
        self.openFindings = openFindings
        self.sentence = sentence
    }
}

public enum QueueFailureKind: String, Sendable, Hashable, Codable {
    case agent
    case verification
    case gatewayBudget
    case start
    case review
}

public struct QueuedTaskResult: Sendable, Hashable, Codable {
    public var id: QueuedTaskID
    public var workspaceID: WorkspaceID?
    public var sessionID: SessionID?
    public var workspaceName: String?
    public var agent: AgentKind?
    public var model: String?
    public var attempts: [QueueAttempt]
    public var review: QueueReviewRecord?
    public var costAtStart: Double
    public var sessionCost: Double
    public var gatewayCost: Double
    public var unpriced: Bool
    public var diff: QueueDiffStat?
    public var pullRequestURL: String?
    public var pullRequestTrouble: String?
    public var needsOwnerSince: Date?
    public var waitingAfterSeq: Int?
    public var delivery: DeliveryID?
    public var limitMoveSince: Date?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var failure: QueueFailureKind?
    public var notes: [String]

    public init(id: QueuedTaskID) {
        self.id = id
        self.attempts = []
        self.costAtStart = 0
        self.sessionCost = 0
        self.gatewayCost = 0
        self.unpriced = false
        self.notes = []
    }

    public var cost: Double { sessionCost + gatewayCost }

    public var lastAttempt: QueueAttempt? { attempts.last }

    public var verifiedGreen: Bool? { lastAttempt?.passed }

    public mutating func note(_ sentence: String) {
        notes.append(sentence)
        if notes.count > 20 { notes.removeFirst(notes.count - 20) }
    }
}
