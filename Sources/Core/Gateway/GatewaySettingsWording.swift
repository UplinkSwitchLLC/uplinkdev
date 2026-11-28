import Foundation

public enum GatewaySettingsWording {
    public static func providerSummary(_ provider: GatewayProvider, hasKey: Bool) -> String {
        let models = provider.modelNames.count
        let counted = models == 0 ? "no models yet" : (models == 1 ? "1 model" : "\(models) models")
        let key = hasKey ? "key in Keychain" : (provider.authStyle == .none ? "no key needed" : "no key")
        return [provider.wire.label, provider.host, counted, key].joined(separator: " \u{00B7} ")
    }

    public static func aliasSummary(_ alias: GatewayModelAlias) -> String {
        var line = target(alias.primary)
        if !alias.fallbacks.isEmpty {
            let verb = alias.failsOver ? "then" : "fallbacks off:"
            line += " \u{00B7} \(verb) " + alias.fallbacks.map(target).joined(separator: ", ")
        }
        if alias.pinsConversations, !alias.fallbacks.isEmpty { line += " \u{00B7} sticky" }
        if let ceiling = alias.maxRequestCost, ceiling > 0 {
            line += " \u{00B7} fallbacks under \(GatewayBudget.dollars(ceiling)) a request"
        }
        return line
    }

    public static func target(_ target: GatewayRouteTarget) -> String {
        guard let effort = target.reasoningEffort, !effort.isEmpty else { return target.label }
        return "\(target.label) (\(effort))"
    }

    public static func plain(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    public static func number(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let value = Double(trimmed), value >= 0 else { return nil }
        return value
    }

    public static func whole(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        guard !trimmed.isEmpty, let value = Int(trimmed), value > 0 else { return nil }
        return value
    }

    public static func discovery(found count: Int) -> String {
        count == 0 ? "Reached. It lists no models." : (count == 1 ? "Reached. 1 model." : "Reached. \(count) models.")
    }
}
