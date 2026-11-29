import CryptoKit
import Foundation
import Synchronization

public struct GatewayResolvedTarget: Sendable, Hashable {
    public var provider: GatewayProvider
    public var model: String
    public var reasoningEffort: String?
    public var profile: GatewayModelProfile?

    public init(provider: GatewayProvider, model: String, reasoningEffort: String? = nil, profile: GatewayModelProfile? = nil) {
        self.provider = provider
        self.model = model
        self.reasoningEffort = reasoningEffort
        self.profile = profile
    }

    public var key: GatewayProfileKey { GatewayProfileKey(provider: provider.id, model: model) }

    public var definition: GatewayModelDefinition? {
        let manual = provider.definition(of: model)
        return profile.map { $0.definition(over: manual) } ?? manual
    }

    public var label: String { "\(provider.id.rawValue)/\(model)" }

    public var price: ModelPrice? {
        if let price = definition?.price { return price }
        let family: AgentKind = provider.wire == .anthropicMessages ? .claudeCode : .codex
        return ModelPrices.pricing(for: model, provider: family)?.base
    }
}

public struct GatewayRoute: Sendable, Hashable {
    public var alias: GatewayModelAlias?
    public var targets: [GatewayResolvedTarget]

    public init(alias: GatewayModelAlias?, targets: [GatewayResolvedTarget]) {
        self.alias = alias
        self.targets = targets
    }

    public var failsOver: Bool { alias?.failsOver ?? false }

    public var pinsConversations: Bool { alias?.pinsConversations ?? false }
}

public enum GatewayRouter {
    public static func resolve(
        _ model: String,
        in configuration: GatewayConfiguration,
        profiles: GatewayProfiles
    ) -> GatewayRoute? {
        guard var route = resolve(model, in: configuration) else { return nil }
        route.targets = route.targets.map { target in
            var target = target
            target.profile = profiles[target.key]
            return target
        }
        return route
    }

    public static func resolve(_ model: String, in configuration: GatewayConfiguration) -> GatewayRoute? {
        let name = model.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        if let alias = configuration.alias(named: name) {
            let targets = alias.targets.compactMap { target -> GatewayResolvedTarget? in
                guard let provider = configuration.provider(target.provider), provider.isEnabled else { return nil }
                return GatewayResolvedTarget(provider: provider, model: target.model, reasoningEffort: target.reasoningEffort)
            }
            return targets.isEmpty ? nil : GatewayRoute(alias: alias, targets: targets)
        }
        if let slash = name.firstIndex(of: "/") {
            let providerID = GatewayProviderID(String(name[..<slash]))
            let upstream = String(name[name.index(after: slash)...])
            if !upstream.isEmpty, let provider = configuration.provider(providerID), provider.isEnabled {
                return GatewayRoute(alias: nil, targets: [GatewayResolvedTarget(provider: provider, model: upstream)])
            }
        }
        let owners = configuration.providers.filter { $0.isEnabled && $0.modelNames.contains(name) }
        guard let provider = owners.first else { return nil }
        return GatewayRoute(alias: nil, targets: [GatewayResolvedTarget(provider: provider, model: name)])
    }

    public static func modelNames(in configuration: GatewayConfiguration) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for alias in configuration.aliases where seen.insert(alias.alias).inserted { out.append(alias.alias) }
        for provider in configuration.providers where provider.isEnabled {
            for model in provider.modelNames {
                let name = "\(provider.id.rawValue)/\(model)"
                if seen.insert(name).inserted { out.append(name) }
            }
        }
        return out
    }

    public static func shouldFailOver(status: Int) -> Bool {
        status == 429 || status == 408 || (500 ... 599).contains(status)
    }

    public static func shouldFailOver(_ failure: GatewayUpstreamError) -> Bool {
        shouldFailOver(status: failure.status) || GatewayRouteTrouble(failure, reached: true) == .outOfCredit
    }

    public static func estimatedInputTokens(bodyBytes: Int) -> Int {
        max(bodyBytes / 4, 1)
    }

    public static func estimatedCost(of target: GatewayResolvedTarget, bodyBytes: Int, maxOutputTokens: Int?) -> Double? {
        guard let price = target.price else { return nil }
        let output = maxOutputTokens ?? target.definition?.maxOutputTokens ?? 4_096
        let usage = TokenUsage(freshInput: estimatedInputTokens(bodyBytes: bodyBytes), output: output)
        return price.cost(of: usage).total
    }

    public struct Plan: Sendable, Hashable {
        public var targets: [GatewayResolvedTarget]
        public var skipped: [String]
    }

    public static func plan(
        _ route: GatewayRoute,
        pinned: GatewayRouteTarget?,
        bodyBytes: Int,
        maxOutputTokens: Int?
    ) -> Plan {
        var ordered = route.targets
        if route.pinsConversations, let pinned,
           let index = ordered.firstIndex(where: { $0.provider.id == pinned.provider && $0.model == pinned.model }),
           index > 0 {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        guard route.failsOver else { return Plan(targets: Array(ordered.prefix(1)), skipped: []) }
        guard let ceiling = route.alias?.maxRequestCost, ceiling > 0 else { return Plan(targets: ordered, skipped: []) }
        let primary = route.targets.first
        var kept: [GatewayResolvedTarget] = []
        var skipped: [String] = []
        for target in ordered {
            if target == primary {
                kept.append(target)
                continue
            }
            if let estimate = estimatedCost(of: target, bodyBytes: bodyBytes, maxOutputTokens: maxOutputTokens), estimate > ceiling {
                skipped.append(
                    "\(target.label) was not tried: this request could cost \(GatewayBudget.dollars(estimate)) there, "
                        + "over the alias's guard of \(GatewayBudget.dollars(ceiling))."
                )
            } else {
                kept.append(target)
            }
        }
        return Plan(targets: kept, skipped: skipped)
    }

    public static func conversationKey(caller: GatewayCaller, alias: String, body: GatewayJSON) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(caller.ledgerKey.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: Data(alias.utf8))
        hasher.update(data: Data([0]))
        if let system = body["system"] ?? body["instructions"] {
            hasher.update(data: Data(stableText(system).utf8))
        }
        hasher.update(data: Data([0]))
        let turns = body["messages"] ?? body["input"]
        if let first = turns?.items?.first(where: { ($0["role"]?.string ?? "user") == "user" }) ?? turns?.items?.first {
            hasher.update(data: Data(stableText(first).utf8))
        } else if let text = turns?.string {
            hasher.update(data: Data(text.utf8))
        }
        return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func stableText(_ value: GatewayJSON) -> String {
        switch value {
        case .string(let text):
            return text
        case .array(let items):
            return items.map(stableText).joined(separator: "\u{1F}")
        case .object(let fields):
            return fields.filter { $0.key != "cache_control" }.map { stableText($0.value) }.joined(separator: "\u{1E}")
        case .number(let literal):
            return literal
        case .bool(let flag):
            return flag ? "true" : "false"
        case .null:
            return ""
        }
    }
}

public final class GatewayPins: Sendable {
    public static let capacity = 4_096

    private struct State {
        var pins: [String: GatewayRouteTarget] = [:]
        var order: [String] = []
    }

    private let state = Mutex(State())

    public init() {}

    public func pin(for key: String) -> GatewayRouteTarget? {
        state.withLock { $0.pins[key] }
    }

    public func set(_ target: GatewayRouteTarget, for key: String) {
        state.withLock { state in
            if state.pins.updateValue(target, forKey: key) == nil {
                state.order.append(key)
                if state.order.count > Self.capacity {
                    let dropped = state.order.removeFirst()
                    state.pins[dropped] = nil
                }
            }
        }
    }

    public func clear() {
        state.withLock { $0 = State() }
    }

    public var count: Int { state.withLock { $0.pins.count } }
}
