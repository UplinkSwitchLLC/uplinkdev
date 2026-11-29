import Foundation

public enum GatewayEmptyAnswer {
    public static let holdThreshold = 8_192
    public static let holdBytes = 1024 * 1024
    public static let fallbackCeiling = 32_000
    public static let smallLimit = 256

    public static func isEmpty(_ response: GatewayCanonicalResponse, limit: Int? = nil) -> Bool {
        let answered = response.parts.contains { part in
            if part.isToolCall { return true }
            return part.text.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        }
        guard !answered else { return false }
        return spentOnLimit(stop: response.stop, usage: response.usage, limit: limit)
    }

    public static func spentOnLimit(stop: GatewayStopReason?, usage: GatewayUsage, limit: Int? = nil) -> Bool {
        stop == .maxTokens || (usage.reasoning > 0 && usage.reasoning >= usage.output) || (limit ?? .max) <= smallLimit
    }

    public static func isContent(_ event: GatewayStreamEvent) -> Bool {
        switch event {
        case .textDelta(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .toolCallStart: true
        default: false
        }
    }

    public static func retryLimit(after limit: Int, profile: GatewayModelProfile?) -> Int? {
        let ceiling = profile?.maxOutputTokens?.value ?? fallbackCeiling
        let next = min(max(limit * 8, 1_024), ceiling)
        return next > limit ? next : nil
    }

    public static func learn(limit: Int, into profile: inout GatewayModelProfile, at date: Date) {
        if let held = profile.minimumOutputBudget, held.value >= limit, held.source != .owner { return }
        profile.set(\.minimumOutputBudget, limit, from: .learned, at: date)
    }

    public static func note(from limit: Int, to raised: Int, model: String) -> String {
        "\(model) answered nothing with an output limit of \(limit), having spent it on reasoning, so the gateway "
            + "sent the request once more with \(raised)."
    }
}
