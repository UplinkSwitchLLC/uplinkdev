import Foundation

public struct NativeOutputBudget: Sendable, Hashable {
    public static let unknownCeilingStart = AnthropicMessagesCodec.fallbackMaxTokens
    public static let minimumThinking = AnthropicMessagesCodec.minimumThinkingBudget
    public static let answerAllowance = AnthropicMessagesCodec.answerAllowance

    public var maxTokens: Int
    public var thinkingBudget: Int?
    public var ceiling: Int?
    public var effortBudget: Int
    public var effort: String?

    public init(maxTokens: Int, thinkingBudget: Int?, ceiling: Int?, effortBudget: Int, effort: String? = nil) {
        self.maxTokens = maxTokens
        self.thinkingBudget = thinkingBudget
        self.ceiling = ceiling
        self.effortBudget = effortBudget
        self.effort = effort
    }

    public static func initial(
        thinking wanted: Int, ceiling: Int?, requested: Int? = nil, effort: String? = nil
    ) -> NativeOutputBudget {
        let known = ceiling.flatMap { $0 > 0 ? $0 : nil }
        let start: Int
        if let requested, requested > 0 {
            start = known.map { min(requested, $0) } ?? requested
        } else if let known {
            start = known
        } else {
            start = max(unknownCeilingStart, wanted > 0 ? max(wanted, minimumThinking) + answerAllowance : 0)
        }
        return NativeOutputBudget(
            maxTokens: start, thinkingBudget: fitted(wanted, into: start), ceiling: known, effortBudget: wanted, effort: effort
        )
    }

    public var sentence: String {
        let limit = "an output limit of \(maxTokens.formatted()) tokens"
        return thinkingBudget.map { limit + ", \($0.formatted()) of them for thinking" } ?? limit
    }

    public var reasoning: GatewayReasoning? {
        thinkingBudget.map { GatewayReasoning(effort: effort ?? GatewayReasoning.effort(forBudget: $0), budgetTokens: $0) }
    }

    public func raised() -> NativeOutputBudget? {
        guard let ceiling else {
            guard let thinking = thinkingBudget, thinking > Self.minimumThinking else { return nil }
            var next = self
            let halved = thinking / 2
            next.thinkingBudget = halved >= Self.minimumThinking ? halved : nil
            next.effort = nil
            return next
        }
        let larger = ceiling
        if larger > maxTokens {
            var next = self
            next.maxTokens = larger
            next.thinkingBudget = Self.fitted(effortBudget, into: larger)
            return next
        }
        guard let thinking = thinkingBudget, thinking > Self.minimumThinking else { return nil }
        var next = self
        let halved = thinking / 2
        next.thinkingBudget = halved >= Self.minimumThinking ? halved : nil
        next.effort = nil
        return next
    }

    static func fitted(_ wanted: Int, into maxTokens: Int) -> Int? {
        guard wanted > 0 else { return nil }
        let allowance = min(answerAllowance, maxTokens / 2)
        let budget = min(max(wanted, minimumThinking), maxTokens - allowance)
        return budget >= minimumThinking ? budget : nil
    }
}
