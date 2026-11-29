import Foundation

public struct DecisionCardReading: Sendable, Hashable, Identifiable {
    public struct Choice: Sendable, Hashable, Identifiable {
        public var number: Int
        public var label: String
        public var description: String?

        public var id: Int { number }
        public var answer: String { String(number) }
    }

    public static let sectionTitle = "Decisions"
    public static let cardTitle = "Decision"
    public static let emptySentence = "No agent is waiting for you to decide anything."
    public static let textPlaceholder = "Answer in your own words"
    public static let sendTitle = "Send"
    public static let menuTitle = "Open Decisions"

    public var id: DecisionID
    public var question: String
    public var detail: String?
    public var choices: [Choice]
    public var allowsText: Bool
    public var origin: String
    public var age: String
    public var expiry: String?
    public var workspaceID: WorkspaceID
    public var sessionID: SessionID

    public init(_ decision: Decision, workspace: String, project: String?, chat: String?, now: Date) {
        id = decision.id
        question = decision.question
        detail = decision.detail
        choices = decision.options.enumerated().map { Choice(number: $0.offset + 1, label: $0.element.label, description: $0.element.description) }
        allowsText = decision.allowsText
        origin = [project.map { "\($0) / \(workspace)" } ?? workspace, chat].compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")
        age = "Asked " + UsageFormat.compactDuration(max(0, now.timeIntervalSince(decision.createdAt))) + " ago"
        expiry = decision.expiresAt.map { at in
            at <= now ? "Expired" : "Expires in " + UsageFormat.compactDuration(at.timeIntervalSince(now))
        }
        workspaceID = decision.workspaceID
        sessionID = decision.sessionID
    }

    public var accessibilityLabel: String {
        (["Decision", question, origin] + choices.map { "Option \($0.number), \($0.label)" }).joined(separator: ", ")
    }
}
