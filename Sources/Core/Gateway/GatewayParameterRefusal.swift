import Foundation

public struct GatewayCorrection: Sendable, Hashable {
    public enum Change: Sendable, Hashable {
        case rename(to: String)
        case remove
        case clamp(Int)
        case value(String)
        case thinking(AnthropicThinkingMode)
    }

    public var parameter: String
    public var change: Change
    public var learns: Bool
    public var message: String

    public init(parameter: String, change: Change, learns: Bool = true, message: String) {
        self.parameter = parameter
        self.change = change
        self.learns = learns
        self.message = message
    }

    public func applied(to body: GatewayJSON) -> GatewayJSON? {
        guard GatewayAdaptation.value(at: parameter, in: body) != nil else { return nil }
        switch change {
        case .rename(let name):
            guard body[name] == nil else { return nil }
            return GatewayAdaptation.renaming(parameter, to: name, in: body)
        case .remove:
            return GatewayAdaptation.setting(parameter, to: nil, in: body)
        case .clamp(let limit):
            return GatewayAdaptation.setting(parameter, to: .integer(limit), in: body)
        case .value(let value):
            return GatewayAdaptation.setting(parameter, to: .string(value), in: body)
        case .thinking(let mode):
            return AnthropicThinking.converting(body, to: mode)
        }
    }

    public var thinkingMode: AnthropicThinkingMode? {
        if case .thinking(let mode) = change { return mode }
        return nil
    }

    public var note: String {
        let quoted = message.count > 160 ? String(message.prefix(160)) + "\u{2026}" : message
        let done = switch change {
        case .rename(let name): "sent \(name) in place of \(parameter)"
        case .remove: "left \(parameter) out"
        case .clamp(let limit): "set \(parameter) to \(limit)"
        case .value(let value): "set \(parameter) to \(value)"
        case .thinking(.adaptive): "sent adaptive thinking with output_config.effort"
        case .thinking(.budget): "sent thinking with a budget_tokens"
        }
        return "The provider refused \(parameter) (\"\(quoted)\"), so the gateway \(done) and sent the request once more."
    }

    public func learn(
        into profile: inout GatewayModelProfile, at date: Date, source: GatewayFactSource = .learned, sent: GatewayJSON? = nil
    ) {
        guard learns else { return }
        switch change {
        case .rename(let name):
            if let parameter = GatewayTokenLimitParameter(rawValue: name) {
                profile.set(\.tokenLimitParameter, parameter, from: source, at: date)
            }
        case .remove:
            profile.refuse(parameter, from: source, at: date)
            if GatewayAdaptation.effortParameters.contains(parameter) {
                profile.set(\.reasoning, GatewayReasoningControl.none, from: source, at: date)
            }
        case .clamp(let limit):
            profile.set(\.maxOutputTokens, limit, from: source, at: date)
        case .value:
            break
        case .thinking(let mode):
            guard let sent, AnthropicThinking.sentMode(in: sent) == mode else { return }
            let values = profile.reasoning?.value.values ?? []
            profile.set(\.reasoning, GatewayReasoningControl(parameter: mode.parameter, values: values), from: source, at: date)
        }
    }
}

public enum GatewayParameterRefusal {
    static let refusalWords = [
        "not supported", "unsupported", "unrecognized", "unrecognised", "unknown", "extra inputs", "not permitted",
        "not allowed", "invalid", "does not support", "only the default", "cannot both", "must be", "between",
        "at most", "is only allowed", "not available", "too large", "exceeds", "less than or equal",
    ]

    public static func correction(
        status: Int,
        message: String,
        body: GatewayJSON,
        wire: GatewayWireProtocol
    ) -> GatewayCorrection? {
        guard status == 400 || status == 422 else { return nil }
        if wire == .anthropicMessages, let mode = AnthropicThinking.refusedMode(status: status, message: message, body: body) {
            return GatewayCorrection(
                parameter: AnthropicThinking.budgetParameter, change: .thinking(mode),
                message: message.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        let text = message.lowercased()
        guard refusalWords.contains(where: text.contains) else { return nil }
        let present = GatewayAdaptation.adjustable.filter { GatewayAdaptation.value(at: $0, in: body) != nil }
        guard !present.isEmpty else { return nil }
        let said = message.trimmingCharacters(in: .whitespacesAndNewlines)

        var named = present.filter { mentions(text, $0) }
        if named.contains("reasoning.effort") { named.remove("reasoning") }
        if named.isEmpty {
            named = present.filter { parameter in
                guard let value = GatewayAdaptation.value(at: parameter, in: body)?.string?.lowercased(), !value.isEmpty else {
                    return false
                }
                return text.contains("\"\(value)\"") || text.contains("'\(value)'")
            }
        }
        if named.isEmpty, text.contains("effort") || text.contains("reasoning") {
            if let effort = GatewayAdaptation.effortParameters.first(where: present.contains) { named = [effort] }
        }
        let limitKey = GatewayAdaptation.limitKey(in: body, wire: wire)
        if named.isEmpty, let limitKey,
           GatewayAdaptation.tokenLimitKeys.contains(where: { mentions(text, $0) }) || text.contains("output token")
            || text.contains("output limit") {
            named = [limitKey]
        }
        if named.contains("temperature"), named.contains("top_p"), text.contains("both") { named = ["top_p"] }
        let order = ["max_tokens", "max_completion_tokens", "max_output_tokens", "output_config.effort", "reasoning.effort"]
        guard let parameter = order.first(where: named.contains) ?? named.min() else { return nil }

        if GatewayAdaptation.tokenLimitKeys.contains(parameter) {
            if let bound = upperBound(in: text),
               let current = GatewayAdaptation.value(at: parameter, in: body)?.int, bound < current, bound > 0 {
                return GatewayCorrection(parameter: parameter, change: .clamp(bound), message: said)
            }
            guard wire == .openAIChat else { return nil }
            let other = insteadName(in: text).flatMap { GatewayAdaptation.tokenLimitKeys.contains($0) ? $0 : nil }
                ?? (parameter == "max_tokens" ? "max_completion_tokens" : "max_tokens")
            guard other != parameter, other != "max_output_tokens" else { return nil }
            return GatewayCorrection(parameter: parameter, change: .rename(to: other), message: said)
        }
        if GatewayAdaptation.effortParameters.contains(parameter),
           let current = GatewayAdaptation.value(at: parameter, in: body)?.string,
           let accepted = acceptedLevels(in: text), !accepted.isEmpty, !accepted.contains(current) {
            return GatewayCorrection(parameter: parameter, change: .value(nearest(current, in: accepted)), learns: false, message: said)
        }
        let conditional = text.contains("only allowed when") || text.contains("only supported when")
        let ranged = upperBound(in: text) != nil || text.contains("greater than") || text.contains("less than")
        return GatewayCorrection(parameter: parameter, change: .remove, learns: !conditional && !ranged, message: said)
    }

    static let commonWords: Set<String> = ["n", "user", "store", "seed", "metadata", "reasoning", "verbosity"]

    static func mentions(_ text: String, _ name: String) -> Bool {
        if commonWords.contains(name) {
            return ["'\(name)'", "\"\(name)\"", "`\(name)`", "\(name):", "parameter \(name)", "\\\"\(name)\\\""]
                .contains(where: text.contains)
        }
        var start = text.startIndex
        while let found = text.range(of: name, range: start ..< text.endIndex) {
            let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            if !isNameCharacter(before), !isNameCharacter(after) { return true }
            start = found.upperBound
        }
        return false
    }

    private static func isNameCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }

    static func upperBound(in text: String) -> Int? {
        let patterns = [
            #"between\s+\d+\s+and\s+(\d+)"#,
            #"at most\s+(\d+)"#,
            #"less than or equal to\s+(\d+)"#,
            #"\[\s*\d+\s*,\s*(\d+)\s*\]"#,
            #"<=\s*(\d+)"#,
            #"maximum(?: value| allowed)?(?: is| of)?:?\s+(\d+)"#,
        ]
        for pattern in patterns {
            guard let regex = try? Regex(pattern), let match = text.firstMatch(of: regex),
                  match.count > 1, let captured = match[1].substring, let number = Int(captured) else { continue }
            return number
        }
        return nil
    }

    static func insteadName(in text: String) -> String? {
        let patterns = [#"use\s+['"`]?([a-z_]+)['"`]?\s+instead"#, #"instead,?\s+use\s+['"`]?([a-z_]+)"#]
        for pattern in patterns {
            guard let regex = try? Regex(pattern), let match = text.firstMatch(of: regex),
                  match.count > 1, let captured = match[1].substring else { continue }
            return String(captured)
        }
        return nil
    }

    static let levels = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    static func acceptedLevels(in text: String) -> [String]? {
        let markers = ["valid levels", "supported values", "one of", "expected", "valid values", "allowed values"]
        guard let marker = markers.compactMap({ text.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) else {
            return nil
        }
        let tail = text[marker.upperBound...]
        let words = tail.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        let found = words.filter(levels.contains)
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
    }

    static func nearest(_ value: String, in accepted: [String]) -> String {
        guard let wanted = levels.firstIndex(of: value.lowercased()) else { return accepted[0] }
        return accepted.min { lhs, rhs in
            let left = abs((levels.firstIndex(of: lhs) ?? 0) - wanted)
            let right = abs((levels.firstIndex(of: rhs) ?? 0) - wanted)
            return left == right ? (levels.firstIndex(of: lhs) ?? 0) > (levels.firstIndex(of: rhs) ?? 0) : left < right
        } ?? accepted[0]
    }
}
