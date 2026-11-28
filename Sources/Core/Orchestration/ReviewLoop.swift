import Foundation

public enum ReviewStopReason: Sendable, Hashable, Codable {
    case cancelled
    case roundLimit
    case reviewerFailed(String)
    case workerFailed(String)
    case unreadable(String)
}

public struct ReviewLoop: Sendable, Hashable, Codable {
    public enum State: Sendable, Hashable, Codable {
        case waitingForReviewer
        case waitingForWorker(round: Int)
        case clean(rounds: Int)
        case stopped(ReviewStopReason)
    }

    public enum Event: Sendable, Hashable {
        case reviewRequested
        case reviewerReplied(ReviewVerdict)
        case workerFinished
        case cancelled
        case limitReached
        case reviewerFailed(String)
        case workerFailed(String)
    }

    public enum Effect: Sendable, Hashable, Codable {
        case askReviewer(round: Int)
        case askReviewerAgain(round: Int, reason: String)
        case sendFindings(round: Int)
        case finish
    }

    public static let defaultRounds = 3
    public static let maximumRounds = 10
    public static let unreadableRetries = 1

    public private(set) var state: State
    public private(set) var round: Int
    public let rounds: Int
    public let nitsCount: Bool
    public private(set) var retries: Int
    public private(set) var findings: [ReviewFinding]

    public init(rounds: Int = ReviewLoop.defaultRounds, nitsCount: Bool = false) {
        self.state = .waitingForWorker(round: 0)
        self.round = 0
        self.rounds = Self.cap(rounds)
        self.nitsCount = nitsCount
        self.retries = 0
        self.findings = []
    }

    public static func cap(_ requested: Int?) -> Int {
        min(max(requested ?? defaultRounds, 1), maximumRounds)
    }

    public var isFinished: Bool {
        switch state {
        case .clean, .stopped: true
        case .waitingForReviewer, .waitingForWorker: false
        }
    }

    public func blocking(_ found: [ReviewFinding]) -> [ReviewFinding] {
        nitsCount ? found : found.filter { $0.severity != .nit }
    }

    public mutating func handle(_ event: Event) -> Effect? {
        guard !isFinished else { return nil }
        switch (state, event) {
        case (_, .cancelled):
            return stop(.cancelled)
        case (_, .limitReached):
            return stop(.roundLimit)
        case (_, .reviewerFailed(let reason)):
            return stop(.reviewerFailed(reason))
        case (_, .workerFailed(let reason)):
            return stop(.workerFailed(reason))
        case (.waitingForWorker(let fixing), .reviewRequested), (.waitingForWorker(let fixing), .workerFinished):
            guard fixing < rounds else { return stop(.roundLimit) }
            round = fixing + 1
            retries = 0
            state = .waitingForReviewer
            return .askReviewer(round: round)
        case (.waitingForReviewer, .reviewerReplied(let verdict)):
            return replied(verdict)
        case (.waitingForReviewer, _), (.waitingForWorker, _), (.clean, _), (.stopped, _):
            return nil
        }
    }

    private mutating func replied(_ verdict: ReviewVerdict) -> Effect? {
        switch verdict {
        case .clean:
            findings = []
            state = .clean(rounds: round)
            return .finish
        case .findings(let found):
            findings = found
            guard !blocking(found).isEmpty else {
                state = .clean(rounds: round)
                return .finish
            }
            guard round < rounds else { return stop(.roundLimit) }
            state = .waitingForWorker(round: round)
            return .sendFindings(round: round)
        case .unreadable(let reason):
            guard retries < Self.unreadableRetries else { return stop(.unreadable(reason)) }
            retries += 1
            return .askReviewerAgain(round: round, reason: reason)
        }
    }

    private mutating func stop(_ reason: ReviewStopReason) -> Effect {
        state = .stopped(reason)
        return .finish
    }
}
