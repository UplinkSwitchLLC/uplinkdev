import Foundation

public enum GatewayAdaptation {
    public static let tokenLimitKeys: Set<String> = ["max_tokens", "max_completion_tokens", "max_output_tokens"]

    public static let adjustable: Set<String> = tokenLimitKeys.union([
        "temperature", "top_p", "top_k", "reasoning_effort", "reasoning", "reasoning.effort", "output_config.effort",
        "parallel_tool_calls", "stream_options", "presence_penalty", "frequency_penalty", "seed", "logprobs",
        "top_logprobs", "n", "user", "metadata", "service_tier", "store", "logit_bias", "prompt_cache_key",
        "safety_identifier", "verbosity",
    ])

    public static let effortParameters = ["output_config.effort", "reasoning_effort", "reasoning.effort", "reasoning"]

    public static func limitKey(in body: GatewayJSON, wire: GatewayWireProtocol) -> String? {
        switch wire {
        case .openAIChat:
            ["max_completion_tokens", "max_tokens"].first { body[$0]?.int != nil }
        case .openAIResponses:
            body["max_output_tokens"]?.int != nil ? "max_output_tokens" : nil
        case .anthropicMessages:
            body["max_tokens"]?.int != nil ? "max_tokens" : nil
        case .gemini:
            body["generationConfig"]?["maxOutputTokens"]?.int != nil ? "generationConfig.maxOutputTokens" : nil
        }
    }

    public static func outputLimit(in body: GatewayJSON, wire: GatewayWireProtocol) -> Int? {
        limitKey(in: body, wire: wire).flatMap { value(at: $0, in: body)?.int }
    }

    public static func settingOutputLimit(_ limit: Int, in body: GatewayJSON, wire: GatewayWireProtocol) -> GatewayJSON {
        let key = limitKey(in: body, wire: wire) ?? defaultLimitKey(wire)
        return setting(key, to: .integer(limit), in: body)
    }

    static func defaultLimitKey(_ wire: GatewayWireProtocol) -> String {
        switch wire {
        case .openAIChat: "max_completion_tokens"
        case .openAIResponses: "max_output_tokens"
        case .anthropicMessages: "max_tokens"
        case .gemini: "generationConfig.maxOutputTokens"
        }
    }

    public static func value(at path: String, in body: GatewayJSON) -> GatewayJSON? {
        let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
        guard let head = body[parts[0]] else { return nil }
        return parts.count == 2 ? head[parts[1]] : head
    }

    public static func setting(_ path: String, to value: GatewayJSON?, in body: GatewayJSON) -> GatewayJSON {
        let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return body.setting(path, to: value) }
        let inner = (body[parts[0]] ?? .object([])).setting(parts[1], to: value)
        if value == nil, inner.members?.isEmpty == true { return body.setting(parts[0], to: nil) }
        return body.setting(parts[0], to: inner)
    }

    public static func renaming(_ key: String, to name: String, in body: GatewayJSON) -> GatewayJSON {
        guard case .object(let fields) = body, body[name] == nil else { return body }
        return .object(fields.map { $0.key == key ? GatewayJSONField(name, $0.value) : $0 })
    }

    static func thinking(
        in body: GatewayJSON, model: String, reasoning: GatewayFact<GatewayReasoningControl>?, mode: AnthropicThinkingMode?
    ) -> (body: GatewayJSON, note: String)? {
        guard let sent = AnthropicThinking.sentMode(in: body),
              let wanted = mode ?? AnthropicThinking.mode(model: model, reasoning: reasoning), wanted != sent,
              let converted = AnthropicThinking.converting(body, to: wanted) else { return nil }
        let decided = reasoning.flatMap { AnthropicThinking.decidingSources.contains($0.source) && $0.value.parameter != nil ? $0 : nil }
        let source = mode != nil ? "the provider's refusal" : decided?.source.label ?? GatewayFactSource.table.label
        let note = wanted == .adaptive
            ? "Sent adaptive thinking with output_config.effort in place of a thinking budget: \(model) takes adaptive thinking (\(source))."
            : "Sent a thinking budget in place of adaptive thinking: \(model) takes thinking.budget_tokens (\(source))."
        return (converted, note)
    }

    public static func prepared(
        _ body: GatewayJSON,
        wire: GatewayWireProtocol,
        model: String,
        profile: GatewayModelProfile?,
        mode: AnthropicThinkingMode? = nil
    ) -> GatewayEncodedRequest {
        var body = body
        var notes: [String] = []
        if wire == .anthropicMessages {
            if let fitted = thinking(in: body, model: model, reasoning: profile?.reasoning, mode: mode) {
                body = fitted.body
                notes.append(fitted.note)
            }
            if let fitted = AnthropicThinking.fittingBudget(body), fitted != body {
                notes.append(
                    fitted["thinking"] == nil
                        ? "Left out thinking: the output limit leaves no room for the smallest thinking budget."
                        : "Lowered the thinking budget below the output limit."
                )
                body = fitted
            }
        }
        if let refused = profile?.refusedParameters {
            for parameter in refused.value where adjustable.contains(parameter) && !tokenLimitKeys.contains(parameter) {
                guard value(at: parameter, in: body) != nil else { continue }
                body = setting(parameter, to: nil, in: body)
                notes.append("Left out \(parameter): \(model) refuses it (\(refused.source.label)).")
            }
        }
        return GatewayEncodedRequest(body: body, notes: notes)
    }

    public static func apply(
        _ profile: GatewayModelProfile?,
        to body: GatewayJSON,
        wire: GatewayWireProtocol,
        model named: String? = nil
    ) -> GatewayEncodedRequest {
        guard let profile else {
            guard let named else { return GatewayEncodedRequest(body: body) }
            return prepared(body, wire: wire, model: named, profile: nil)
        }
        var body = body
        var notes: [String] = []
        let model = profile.key.model

        if wire == .openAIChat, let wanted = profile.tokenLimitParameter,
           wanted.value != .maxOutputTokens, body[wanted.value.rawValue] == nil,
           let present = limitKey(in: body, wire: wire), present != wanted.value.rawValue {
            body = renaming(present, to: wanted.value.rawValue, in: body)
            notes.append("Sent \(wanted.value.rawValue) in place of \(present): \(model) takes \(wanted.value.rawValue) (\(wanted.source.label)).")
        }

        if let limit = outputLimit(in: body, wire: wire) {
            if let floor = profile.minimumOutputBudget, limit < floor.value {
                let raised = min(floor.value, profile.maxOutputTokens?.value ?? floor.value)
                if raised > limit {
                    body = settingOutputLimit(raised, in: body, wire: wire)
                    notes.append(
                        "Raised the output limit from \(limit) to \(raised): below that \(model) spends it all on "
                            + "reasoning and answers empty (\(floor.source.label))."
                    )
                }
            } else if let ceiling = profile.maxOutputTokens, ceiling.source.rank >= GatewayFactSource.probed.rank,
                      limit > ceiling.value {
                body = settingOutputLimit(ceiling.value, in: body, wire: wire)
                notes.append("Lowered the output limit from \(limit) to \(ceiling.value), the most \(model) accepts (\(ceiling.source.label)).")
            }
        }
        let ready = prepared(body, wire: wire, model: model, profile: profile)
        return GatewayEncodedRequest(body: ready.body, notes: notes + ready.notes)
    }
}
