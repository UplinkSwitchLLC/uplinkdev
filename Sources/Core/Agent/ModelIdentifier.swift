import Foundation

public struct ModelIdentifier: Equatable, Sendable {
    public var model: String
    public var kind: AgentKind?
    public var namesBackend: Bool
    public var routesThroughGateway: Bool

    public init(model: String, kind: AgentKind? = nil, namesBackend: Bool = false, routesThroughGateway: Bool = false) {
        self.model = model
        self.kind = kind
        self.namesBackend = namesBackend
        self.routesThroughGateway = routesThroughGateway
    }

    public static func resolve(
        _ raw: String,
        models: [AgentKind: [AgentModel]] = [:]
    ) -> ModelIdentifier {
        resolve(raw, lookup: ModelLookup(models))
    }

    public static func resolve(_ raw: String, lookup: ModelLookup) -> ModelIdentifier {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ModelIdentifier(model: raw) }
        if let name = GatewayModelName.name(in: trimmed) {
            return ModelIdentifier(model: name, routesThroughGateway: true)
        }

        guard let (named, rest) = namespaced(trimmed) else {
            if ClaudeModelRank.recognises(trimmed) {
                return ModelIdentifier(model: trimmed, kind: .claudeCode)
            }
            for kind in AgentKind.runnable where kind != .claudeCode {
                if let match = lookup.model(named: trimmed, on: kind) {
                    return ModelIdentifier(model: match, kind: kind)
                }
            }
            if GrokModelRank.recognises(trimmed) {
                return ModelIdentifier(model: trimmed, kind: .grok)
            }
            return ModelIdentifier(model: trimmed)
        }

        let model = named == .claudeCode ? rest : lookup.model(named: rest, on: named) ?? rest
        return ModelIdentifier(model: model, kind: named, namesBackend: true)
    }

    public static func correction(
        model raw: String,
        on kind: AgentKind,
        hasSpoken: Bool,
        models: [AgentKind: [AgentModel]] = [:]
    ) -> ModelIdentifier? {
        let resolved = resolve(raw, models: models)
        guard !resolved.routesThroughGateway else { return nil }
        let moved = !hasSpoken && resolved.namesBackend ? resolved.kind : nil
        let settled = moved ?? kind
        guard resolved.model != raw || settled != kind else { return nil }
        return ModelIdentifier(model: resolved.model, kind: settled, namesBackend: resolved.namesBackend)
    }

    private static func namespaced(_ value: String) -> (AgentKind, String)? {
        guard let colon = value.firstIndex(of: ":") else { return nil }
        let head = normalised(String(value[value.startIndex..<colon]))
        guard let kind = AgentKind.runnable.first(where: { names(head, $0) }) else { return nil }
        let rest = value[value.index(after: colon)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }
        return (kind, rest)
    }

    private static func names(_ head: String, _ kind: AgentKind) -> Bool {
        !head.isEmpty && [kind.rawValue, kind.label, kind.executableName]
            .contains { normalised($0) == head }
    }

    static func normalised(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
