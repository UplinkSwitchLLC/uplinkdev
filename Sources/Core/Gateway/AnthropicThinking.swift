import Foundation

public enum AnthropicThinkingMode: String, Sendable, Hashable {
    case adaptive
    case budget

    public var parameter: String {
        switch self {
        case .adaptive: AnthropicThinking.effortParameter
        case .budget: AnthropicThinking.budgetParameter
        }
    }

    public var other: AnthropicThinkingMode {
        self == .adaptive ? .budget : .adaptive
    }
}

public enum AnthropicThinking {
    public static let effortParameter = "output_config.effort"
    public static let budgetParameter = "thinking"
    public static let levels = ["low", "medium", "high", "xhigh", "max"]
    public static let adaptiveFamilies: Set<String> = ["fable", "mythos"]
    public static let families: Set<String> = ["opus", "sonnet", "haiku", "fable", "mythos"]

    public static func mode(model: String, reasoning: GatewayReasoningControl?) -> AnthropicThinkingMode? {
        switch reasoning?.parameter {
        case effortParameter?: .adaptive
        case budgetParameter?: .budget
        default: tableMode(model)
        }
    }

    public static func tableMode(_ model: String) -> AnthropicThinkingMode? {
        guard let release = release(of: model) else { return nil }
        if adaptiveFamilies.contains(release.family) { return .adaptive }
        return (release.major, release.minor) >= (4, 6) ? .adaptive : .budget
    }

    public static func release(of model: String) -> (family: String, major: Int, minor: Int)? {
        let lowered = model.lowercased()
        guard let start = lowered.range(of: "claude-") else { return nil }
        let words = lowered[start.upperBound...].split(separator: "-").map(String.init)
        guard let familyIndex = words.firstIndex(where: families.contains) else { return nil }
        let family = words[familyIndex]
        let after = Array(words[(familyIndex + 1)...]).compactMap(versionPart)
        if let major = after.first {
            return (family, major, after.count > 1 ? after[1] : 0)
        }
        let before = Array(words[..<familyIndex]).compactMap(versionPart)
        guard let major = before.first else { return nil }
        return (family, major, before.count > 1 ? before[1] : 0)
    }

    private static func versionPart(_ word: String) -> Int? {
        guard word.count <= 2, let number = Int(word) else { return nil }
        return number
    }

    public static func level(for reasoning: GatewayReasoning) -> String? {
        if let effort = reasoning.effort?.lowercased() {
            if effort == "none" || effort == "off" { return nil }
            if levels.contains(effort) { return effort }
            if effort == "minimal" { return "low" }
        }
        if let budget = reasoning.budgetTokens, budget > 0 {
            let derived = GatewayReasoning.effort(forBudget: budget)
            return derived == "minimal" ? "low" : derived
        }
        return reasoning.effort == nil ? nil : "medium"
    }

    public static func sentMode(in body: GatewayJSON) -> AnthropicThinkingMode? {
        switch body["thinking"]?["type"]?.string {
        case "enabled": .budget
        case "adaptive": .adaptive
        default: nil
        }
    }

    public static func converting(_ body: GatewayJSON, to mode: AnthropicThinkingMode) -> GatewayJSON? {
        guard let sent = sentMode(in: body), sent != mode else { return nil }
        switch mode {
        case .adaptive:
            let budget = body["thinking"]?["budget_tokens"]?.int ?? AnthropicMessagesCodec.minimumThinkingBudget
            let effort = body["output_config"]?["effort"]?.string ?? level(for: GatewayReasoning(budgetTokens: budget)) ?? "medium"
            let adapted = body.setting("thinking", to: .fields(["type": .string("adaptive")]))
            return GatewayAdaptation.setting(effortParameter, to: .string(effort), in: adapted)
        case .budget:
            let effort = body["output_config"]?["effort"]?.string ?? "medium"
            var budget = max(GatewayReasoning.budget(forEffort: effort), AnthropicMessagesCodec.minimumThinkingBudget)
            var out = GatewayAdaptation.setting(effortParameter, to: nil, in: body)
            let limit = out["max_tokens"]?.int ?? AnthropicMessagesCodec.fallbackMaxTokens
            if limit <= budget {
                let fitted = limit - min(AnthropicMessagesCodec.answerAllowance, limit / 2)
                if fitted >= AnthropicMessagesCodec.minimumThinkingBudget {
                    budget = fitted
                } else {
                    out = out.setting("max_tokens", to: .integer(budget + AnthropicMessagesCodec.answerAllowance))
                }
            }
            return out.setting("thinking", to: .fields(["type": .string("enabled"), "budget_tokens": .integer(budget)]))
        }
    }

    public static func refusedMode(status: Int, message: String, body: GatewayJSON) -> AnthropicThinkingMode? {
        guard status == 400 || status == 422, let sent = sentMode(in: body) else { return nil }
        let text = message.lowercased()
        guard text.contains("thinking") || text.contains("budget_tokens") || text.contains("adaptive") else { return nil }
        switch sent {
        case .budget:
            let wantsAdaptive = text.contains("adaptive") || (text.contains("budget_tokens") && refuses(text))
            return wantsAdaptive ? .adaptive : nil
        case .adaptive:
            let refusesAdaptive = text.contains("adaptive") && refuses(text) && !text.contains("requires adaptive")
            let wantsBudget = text.contains("budget_tokens") && (text.contains("required") || text.contains("requires"))
            return refusesAdaptive || wantsBudget ? .budget : nil
        }
    }

    private static func refuses(_ text: String) -> Bool {
        ["not supported", "unsupported", "does not support", "invalid", "unknown", "not allowed", "deprecated", "removed",
         "use ", "instead"].contains(where: text.contains)
    }
}
