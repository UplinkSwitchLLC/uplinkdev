import Foundation

public enum QueueWait: Sendable, Hashable, Codable {
    case dependencies([QueuedTaskID])
    case accountReset(Date)
}

public enum QueuedTaskState: Sendable, Hashable, Codable {
    case queued
    case waiting(on: QueueWait)
    case running(WorkspaceID)
    case verifying(attempt: Int)
    case reviewing(round: Int)
    case succeeded
    case failed(reason: String)
    case blocked(reason: String)
    case cancelled

    public var isFinished: Bool {
        switch self {
        case .succeeded, .failed, .blocked, .cancelled: true
        case .queued, .waiting, .running, .verifying, .reviewing: false
        }
    }

    public var isLive: Bool {
        switch self {
        case .running, .verifying, .reviewing: true
        case .queued, .waiting, .succeeded, .failed, .blocked, .cancelled: false
        }
    }

    public var name: String {
        switch self {
        case .queued: "queued"
        case .waiting: "waiting"
        case .running: "running"
        case .verifying: "verifying"
        case .reviewing: "reviewing"
        case .succeeded: "succeeded"
        case .failed: "failed"
        case .blocked: "blocked"
        case .cancelled: "cancelled"
        }
    }
}

public enum QueuedTaskEvent: Sendable, Hashable {
    case dependenciesPending([QueuedTaskID])
    case dependenciesMet
    case started(WorkspaceID)
    case turnEnded(attempt: Int)
    case retrying(WorkspaceID)
    case reviewStarted(round: Int)
    case reviewEnded(attempt: Int)
    case parked(until: Date)
    case resumed(WorkspaceID)
    case succeeded
    case failed(String)
    case blocked(String)
    case cancelled
    case requeued
}

public extension QueuedTaskState {
    func transition(on event: QueuedTaskEvent) -> StateTransition<QueuedTaskState> {
        switch event {
        case .dependenciesPending(let pending):
            switch self {
            case .queued: return .moves(to: .waiting(on: .dependencies(pending)))
            case .waiting(.dependencies(let current)):
                return current == pending ? .unchanged : .moves(to: .waiting(on: .dependencies(pending)))
            default: return .refused
            }

        case .dependenciesMet:
            if case .waiting(.dependencies) = self { return .moves(to: .queued) }
            return self == .queued ? .unchanged : .refused

        case .started(let workspace):
            return self == .queued ? .moves(to: .running(workspace)) : .refused

        case .turnEnded(let attempt):
            if case .running = self { return .moves(to: .verifying(attempt: attempt)) }
            return .refused

        case .retrying(let workspace):
            if case .verifying = self { return .moves(to: .running(workspace)) }
            return .refused

        case .reviewStarted(let round):
            switch self {
            case .running, .verifying: return .moves(to: .reviewing(round: round))
            case .reviewing(let current): return current == round ? .unchanged : .moves(to: .reviewing(round: round))
            default: return .refused
            }

        case .reviewEnded(let attempt):
            if case .reviewing = self { return .moves(to: .verifying(attempt: attempt)) }
            return .refused

        case .parked(let until):
            if case .running = self { return .moves(to: .waiting(on: .accountReset(until))) }
            if case .waiting(.accountReset(let current)) = self {
                return current == until ? .unchanged : .moves(to: .waiting(on: .accountReset(until)))
            }
            return .refused

        case .resumed(let workspace):
            if case .waiting(.accountReset) = self { return .moves(to: .running(workspace)) }
            return .refused

        case .succeeded:
            if isLive { return .moves(to: .succeeded) }
            return self == .succeeded ? .unchanged : .refused

        case .failed(let reason):
            guard !isFinished else { return .refused }
            return .moves(to: .failed(reason: reason))

        case .blocked(let reason):
            switch self {
            case .queued, .waiting(.dependencies): return .moves(to: .blocked(reason: reason))
            case .blocked: return .unchanged
            default: return .refused
            }

        case .cancelled:
            if self == .cancelled { return .unchanged }
            return isFinished ? .refused : .moves(to: .cancelled)

        case .requeued:
            switch self {
            case .failed, .blocked, .cancelled: return .moves(to: .queued)
            default: return .refused
            }
        }
    }
}
