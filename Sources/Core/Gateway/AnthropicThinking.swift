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

    public static let decidingSources: Set<GatewayFactSource> = [.probed, .learned, .owner]

    public static func mode(model: String, reasoning: GatewayFact<GatewayReasoningControl>?) -> AnthropicThinkingMode? {
        if let reasoning, decidingSources.contains(reasoning.source) {
            switch reasoning.value.parameter {
            case effortParameter?: return .adaptive
            case budgetParameter?: return .budget
            default: break
            }
        }
        return tableMode(model)
    }

    public static func tableMode(_ model: String) -> AnthropicThinkingMode? {
        guard let release = release(of: model) else { return nil }
        if adaptiveFamilies.contains(release.family) { return .adaptive }
        return (release.major, release.minor) >= (4, 6) ? .adaptive : .budget
    }

    static let familyFirst =
        #"(?:^|[/.:@])claude-(opus|sonnet|haiku|fable|mythos)-(\d{1,2})(?:[.-](\d{1,2}))?(?=$|[-@:_])"#
    static let versionFirst =
        #"(?:^|[/.:@])claude-(\d{1,2})(?:[.-](\d{1,2}))?-(opus|sonnet|haiku)(?=$|[-@:_])"#

    public static func release(of model: String) -> (family: String, major: Int, minor: Int)? {
        let bare = model.lowercased().replacing(#/\[[^\]]*\]/#, with: "").trimmingCharacters(in: .whitespaces)
        if let pattern = try? Regex(familyFirst), let match = try? pattern.firstMatch(in: bare),
           let family = match.output[1].substring, let major = match.output[2].substring.flatMap({ Int($0) }) {
            return (String(family), major, match.output[3].substring.flatMap { Int($0) } ?? 0)
        }
        if let pattern = try? Regex(versionFirst), let match = try? pattern.firstMatch(in: bare),
           let family = match.output[3].substring, let major = match.output[1].substring.flatMap({ Int($0) }) {
            return (String(family), major, match.output[2].substring.flatMap { Int($0) } ?? 0)
        }
        return nil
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
            let wanted = max(GatewayReasoning.budget(forEffort: effort), AnthropicMessagesCodec.minimumThinkingBudget)
            let out = GatewayAdaptation.setting(effortParameter, to: nil, in: body)
                .setting("thinking", to: .fields(["type": .string("enabled"), "budget_tokens": .integer(wanted)]))
            return fittingBudget(out) ?? out
        }
    }

    public static func fitted(_ wanted: Int, under limit: Int) -> Int? {
        let minimum = AnthropicMessagesCodec.minimumThinkingBudget
        guard limit > minimum else { return nil }
        guard wanted >= limit || wanted < minimum else { return wanted }
        let room = limit - min(AnthropicMessagesCodec.answerAllowance, limit / 2)
        return max(min(wanted, room), minimum)
    }

    public static func fittingBudget(_ body: GatewayJSON) -> GatewayJSON? {
        guard sentMode(in: body) == .budget, let wanted = body["thinking"]?["budget_tokens"]?.int else { return nil }
        let limit = body["max_tokens"]?.int ?? AnthropicMessagesCodec.fallbackMaxTokens
        guard let budget = fitted(wanted, under: limit) else { return body.setting("thinking", to: nil) }
        guard budget != wanted else { return body }
        return body.setting("thinking", to: .fields(["type": .string("enabled"), "budget_tokens": .integer(budget)]))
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
