import Foundation

public enum QueueRecovery {
    public struct Facts: Sendable, Equatable {
        public var workspaceExists: Bool
        public var chatExists: Bool
        public var midTurn: Bool
        public var messageWaiting: Bool
        public var endedAfterMarker: Bool

        public init(
            workspaceExists: Bool, chatExists: Bool, midTurn: Bool = false, messageWaiting: Bool = false,
            endedAfterMarker: Bool = false
        ) {
            self.workspaceExists = workspaceExists
            self.chatExists = chatExists
            self.midTurn = midTurn
            self.messageWaiting = messageWaiting
            self.endedAfterMarker = endedAfterMarker
        }
    }

    public enum Decision: Sendable, Equatable {
        case carryOn
        case resend
        case verifyAgain
        case fail(String)
    }

    public static let workspaceGone = "Its workspace or chat was gone when UplinkDev started again."

    public static func decide(_ state: QueuedTaskState, facts: Facts) -> Decision {
        switch state {
        case .running:
            guard facts.workspaceExists, facts.chatExists else { return .fail(workspaceGone) }
            if facts.midTurn || facts.messageWaiting || facts.endedAfterMarker { return .carryOn }
            return .resend
        case .verifying:
            guard facts.workspaceExists else { return .fail(workspaceGone) }
            return .verifyAgain
        case .reviewing:
            guard facts.workspaceExists, facts.chatExists else { return .fail(workspaceGone) }
            return .carryOn
        case .queued, .waiting, .succeeded, .failed, .blocked, .cancelled:
            return .carryOn
        }
    }
}
