import Foundation

public enum NativeReplyShape: Sendable, Hashable {
    case complete
    case empty
    case cutText
    case cutCall

    public init(_ response: GatewayCanonicalResponse) {
        let hasCall = response.parts.contains { if case .toolCall = $0 { true } else { false } }
        let hasText = response.parts.contains { part in
            if case .text(let text, _) = part { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return false
        }
        let atLimit = response.stop == .maxTokens
        switch (hasCall, hasText, atLimit) {
        case (true, _, true): self = .cutCall
        case (false, false, _): self = .empty
        case (false, true, true): self = .cutText
        default: self = .complete
        }
    }

    public func retryBudget(after budget: NativeOutputBudget, response: GatewayCanonicalResponse) -> NativeOutputBudget? {
        switch self {
        case .complete: nil
        case .empty: budget.raised() ?? (response.stop == .maxTokens ? nil : budget)
        case .cutText, .cutCall: budget.raised()
        }
    }

    public func retrySentence(
        from budget: NativeOutputBudget, to next: NativeOutputBudget, response: GatewayCanonicalResponse
    ) -> String {
        let again = next == budget ? "Asking once more." : "Asking again with \(next.sentence)."
        switch self {
        case .complete:
            return ""
        case .empty:
            let thought = response.parts.contains { if case .thinking = $0 { true } else { false } }
            if thought || response.stop == .maxTokens || response.usage.reasoning > 0 {
                return "The reply was empty, which usually means the thinking used all of \(budget.sentence). " + again
            }
            return "The model sent an empty reply. " + again
        case .cutText:
            return "The reply stopped at \(budget.sentence) before it was finished. " + again
        case .cutCall:
            return "A tool call was cut off by \(budget.sentence), so it was not run. " + again
        }
    }

    public func endingSentence(budget: NativeOutputBudget, retried: Bool) -> String {
        let why = retried ? "again, with \(budget.sentence)" : "with \(budget.sentence), and that cannot be raised for this model"
        switch self {
        case .complete:
            return ""
        case .empty:
            return "The model sent an empty reply \(why), so the turn ended. A lower effort or a model with a larger output limit may help."
        case .cutText:
            return "The reply was cut off \(why), so the turn ended with the reply as far as it got."
        case .cutCall:
            return "A tool call was cut off \(why), so it was not run and the turn ended."
        }
    }
}
