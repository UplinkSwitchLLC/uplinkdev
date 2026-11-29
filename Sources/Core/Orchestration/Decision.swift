import Foundation

public struct DecisionOption: Codable, Sendable, Hashable {
    public var label: String
    public var description: String?

    public init(label: String, description: String? = nil) {
        self.label = label
        self.description = description
    }
}

public enum DecisionAnswerer: Codable, Sendable, Hashable {
    case owner
    case lead(WorkspaceID)

    public var word: String {
        switch self {
        case .owner: "owner"
        case .lead: "lead"
        }
    }
}

public struct DecisionAnswer: Codable, Sendable, Hashable {
    public var option: Int?
    public var text: String?
    public var at: Date
    public var by: DecisionAnswerer

    public init(option: Int?, text: String?, at: Date, by: DecisionAnswerer) {
        self.option = option
        self.text = text
        self.at = at
        self.by = by
    }
}

public enum DecisionState: Codable, Sendable, Hashable {
    case open
    case answered(DecisionAnswer)
    case withdrawn(at: Date)
    case expired(at: Date)

    public var word: String {
        switch self {
        case .open: "open"
        case .answered: "answered"
        case .withdrawn: "withdrawn"
        case .expired: "expired"
        }
    }

    public var closedAt: Date? {
        switch self {
        case .open: nil
        case .answered(let answer): answer.at
        case .withdrawn(let at), .expired(let at): at
        }
    }
}

public struct DecisionDelivery: Codable, Sendable, Hashable {
    public var message: WorkspaceMessageID
    public var claimedAt: Date
    public var deliveredAt: Date?

    public init(message: WorkspaceMessageID, claimedAt: Date, deliveredAt: Date? = nil) {
        self.message = message
        self.claimedAt = claimedAt
        self.deliveredAt = deliveredAt
    }
}

public struct Decision: Codable, Sendable, Hashable, Identifiable {
    public static let maximumQuestion = 500
    public static let maximumDetail = 4_000
    public static let maximumLabel = 80
    public static let maximumOptionDescription = 500
    public static let maximumText = 4_000
    public static let optionRange = 2...6
    public static let maximumExpiry: TimeInterval = 7 * 24 * 60 * 60
    public static let openPerChat = 3
    public static let openPerWorkspace = 10
    public static let keptClosed: TimeInterval = 30 * 24 * 60 * 60
    public static let keptClosedCount = 500

    public var id: DecisionID
    public var workspaceID: WorkspaceID
    public var sessionID: SessionID
    public var question: String
    public var detail: String?
    public var options: [DecisionOption]
    public var allowsText: Bool
    public var createdAt: Date
    public var expiresAt: Date?
    public var state: DecisionState
    public var delivery: DecisionDelivery?

    public init(
        id: DecisionID = .new(),
        workspaceID: WorkspaceID,
        sessionID: SessionID,
        question: String,
        detail: String? = nil,
        options: [DecisionOption],
        allowsText: Bool = false,
        createdAt: Date = Date(),
        expiresAt: Date? = nil,
        state: DecisionState = .open
    ) {
        self.id = id
        self.workspaceID = workspaceID
        self.sessionID = sessionID
        self.question = question
        self.detail = detail
        self.options = options
        self.allowsText = allowsText
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.state = state
    }

    public var isOpen: Bool { state == .open }

    public func isOpen(at now: Date) -> Bool {
        isOpen && !hasExpired(at: now)
    }

    public func hasExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt
    }

    public var isDelivering: Bool {
        guard let delivery else { return false }
        return delivery.deliveredAt == nil
    }

    public var holdsChat: Bool { isOpen || isDelivering }

    public var answer: DecisionAnswer? {
        if case .answered(let answer) = state { return answer }
        return nil
    }

    public var chosen: DecisionOption? {
        guard let index = answer?.option, options.indices.contains(index) else { return nil }
        return options[index]
    }
}
