import Foundation

public enum DecisionRefusal: Error, Sendable, Equatable {
    case noQuestion
    case tooLong(field: String, limit: Int)
    case hiddenCharacters(field: String)
    case lineBreak(field: String)
    case optionCount(Int)
    case emptyLabel(Int)
    case repeatedLabel(String)
    case badExpiry
    case chatFull
    case workspaceFull
    case notAWorkspaceChat
    case unknown(String)
    case notOpen(String, state: String)
    case expired(String)
    case noChoice(allowsText: Bool)
    case noSuchOption(String, count: Int)
    case textNotAllowed
    case notDelivered(String)
    case unreadable(String)

    public var sentence: String {
        switch self {
        case .noQuestion:
            "decision_ask needs 'question': the choice you want the owner to make, in one or two sentences."
        case .tooLong(let field, let limit):
            "'\(field)' is longer than \(limit) characters. Shorten it and ask again."
        case .hiddenCharacters(let field):
            "'\(field)' holds invisible tag characters or direction controls, which would show the owner one text "
                + "and say another. Remove them and ask again."
        case .lineBreak(let field):
            "'\(field)' holds a line break or another control character. Keep it to one line."
        case .optionCount(let count):
            "A decision offers between \(Decision.optionRange.lowerBound) and \(Decision.optionRange.upperBound) "
                + "options, and this one has \(count). Pass 'options' as a list of objects with a short 'label'."
        case .emptyLabel(let number):
            "Option \(number) has no label. Every option needs a short label the owner can press."
        case .repeatedLabel(let label):
            "Two options share the label '\(WorkspaceMessage.oneLine(label))'. Give each option a label of its own."
        case .badExpiry:
            "'expires_in_minutes' is a whole number of minutes between 1 and \(Int(Decision.maximumExpiry / 60)), "
                + "which is seven days. Leave it out for a decision that waits until it is answered."
        case .chatFull:
            "This chat already has \(Decision.openPerChat) decisions waiting for the owner. Wait for an answer, or "
                + "withdraw one with decision_withdraw, before asking another. Retrying now will fail the same way."
        case .workspaceFull:
            "This workspace already has \(Decision.openPerWorkspace) decisions waiting for the owner across its chats. "
                + "Wait for answers, or withdraw one, before asking another."
        case .notAWorkspaceChat:
            "Decisions are asked from a chat in a UplinkDev workspace, and this connection is not one."
        case .unknown(let id):
            "There is no decision '\(WorkspaceMessage.oneLine(id))' that this connection can see. decision_list or "
                + "decision_status lists the ones it can. Retrying with the same id will fail the same way."
        case .notOpen(let id, let state):
            "The decision '\(id)' is \(state), so it can no longer be answered or withdrawn."
        case .expired(let id):
            "The decision '\(id)' has expired, so it can no longer be answered."
        case .noChoice(let allowsText):
            allowsText
                ? "decision_answer needs 'option' (its number or its label), 'text', or both."
                : "decision_answer needs 'option': the number or the label of one of the decision's options."
        case .noSuchOption(let given, let count):
            "'\(WorkspaceMessage.oneLine(given))' is not one of the options. Pass a number from 1 to \(count), or "
                + "one of the labels exactly as listed."
        case .textNotAllowed:
            "This decision takes one of its options and no free text. Leave 'text' out."
        case .notDelivered(let reason):
            "The answer could not be put in the asking chat, so the decision is still open: \(reason)"
        case .unreadable(let reason):
            "UplinkDev could not read or save its decisions: \(reason)"
        }
    }
}
