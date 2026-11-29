import Foundation

public struct GatewayModelRow: Sendable, Hashable, Identifiable {
    public struct Fact: Sendable, Hashable, Identifiable {
        public var name: String
        public var value: String
        public var source: GatewayFactSource?

        public var id: String { name }

        public var isOwnerEdit: Bool { source == .owner }

        public var line: String {
            let said = value.isEmpty || value == "yes" || value == "no" ? name : "\(name) \(value)"
            return source.map { "\(said), from \($0.label)" } ?? said
        }
    }

    public var key: GatewayProfileKey
    public var title: String
    public var isDefinedByHand: Bool
    public var facts: [Fact]
    public var capabilities: [Fact]
    public var probedAt: Date?

    public var id: GatewayProfileKey { key }

    public var summary: String {
        (facts.map { "\($0.name) \($0.value)" } + [capabilities.isEmpty ? "capabilities not yet known" : capabilities.map(\.name).joined(separator: ", ")])
            .joined(separator: " \u{00B7} ")
    }

    public static func rows(for provider: GatewayProvider, profiles: GatewayProfiles) -> [GatewayModelRow] {
        provider.modelNames.map { model in
            row(for: GatewayProfileKey(provider: provider.id, model: model), provider: provider, profile: profiles[GatewayProfileKey(provider: provider.id, model: model)])
        }
    }

    public static func row(for key: GatewayProfileKey, provider: GatewayProvider, profile: GatewayModelProfile?) -> GatewayModelRow {
        let manual = provider.definition(of: key.model)
        var facts: [Fact] = []
        func add(_ name: String, _ manualValue: Int?, _ fact: GatewayFact<Int>?) {
            if let manualValue {
                facts.append(Fact(name: name, value: count(manualValue), source: .owner))
            } else if let fact {
                facts.append(Fact(name: name, value: count(fact.value), source: fact.source))
            }
        }
        add("window", manual?.contextWindow, profile?.contextWindow)
        add("output", manual?.maxOutputTokens, profile?.maxOutputTokens)
        if let manual, manual.isPriced {
            facts.append(Fact(name: "price", value: price(manual.inputPrice, manual.outputPrice), source: .owner))
        } else if let profile, profile.isPriced {
            facts.append(Fact(
                name: "price", value: price(profile.inputPrice?.value, profile.outputPrice?.value),
                source: profile.inputPrice?.source ?? profile.outputPrice?.source
            ))
        }
        if let floor = profile?.minimumOutputBudget, floor.value > GatewayModelProbe.budgetLadder[0] {
            facts.append(Fact(name: "needs at least", value: count(floor.value), source: floor.source))
        }
        if let limit = profile?.tokenLimitParameter {
            facts.append(Fact(name: "limit sent as", value: limit.value.rawValue, source: limit.source))
        }
        if let refused = profile?.refusedParameters, !refused.value.isEmpty {
            facts.append(Fact(name: "leaves out", value: refused.value.joined(separator: ", "), source: refused.source))
        }

        var capabilities: [Fact] = []
        func flag(_ name: String, _ fact: GatewayFact<Bool>?) {
            guard let fact else { return }
            capabilities.append(Fact(name: fact.value ? name : "no \(name)", value: fact.value ? "yes" : "no", source: fact.source))
        }
        flag("tools", profile?.tools)
        if let calls = profile?.toolCalls, calls.value == .text {
            capabilities.append(Fact(name: "tool calls as text", value: calls.value.label, source: calls.source))
        }
        flag("parallel calls", profile?.parallelToolCalls)
        flag("vision", profile?.vision)
        if let reasoning = profile?.reasoning {
            capabilities.append(Fact(
                name: reasoning.value.parameter.map { "reasoning (\($0))" } ?? "no reasoning",
                value: reasoning.value.values.joined(separator: ", "), source: reasoning.source
            ))
        }
        flag("structured output", profile?.structuredOutput)
        flag("prompt caching", profile?.promptCaching)
        flag("stream usage", profile?.streamUsage)
        if let headers = profile?.rateLimitHeaders, !headers.value.isEmpty {
            capabilities.append(Fact(name: "rate limit headers", value: headers.value.joined(separator: ", "), source: headers.source))
        }
        let title = manual.map(\.title) ?? profile?.displayName ?? key.model
        return GatewayModelRow(
            key: key, title: title, isDefinedByHand: manual != nil, facts: facts, capabilities: capabilities,
            probedAt: profile?.probedAt
        )
    }

    static func count(_ tokens: Int) -> String {
        WireInspectorRow.count(tokens)
    }

    static func price(_ input: Double?, _ output: Double?) -> String {
        "$\(GatewaySettingsWording.plain(input ?? 0)) in, $\(GatewaySettingsWording.plain(output ?? 0)) out per 1M"
    }
}
