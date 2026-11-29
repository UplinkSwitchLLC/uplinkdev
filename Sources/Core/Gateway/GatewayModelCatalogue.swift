import Foundation

public struct GatewayDiscoveredModel: Sendable, Hashable {
    public var model: String
    public var displayName: String?
    public var contextWindow: Int?
    public var maxOutputTokens: Int?
    public var inputPrice: Double?
    public var cachedInputPrice: Double?
    public var outputPrice: Double?
    public var tools: Bool?
    public var parallelToolCalls: Bool?
    public var vision: Bool?
    public var reasoning: Bool?
    public var structuredOutput: Bool?
    public var promptCaching: Bool?

    public init(model: String) {
        self.model = model
    }

    public var declaresAnything: Bool {
        contextWindow != nil || maxOutputTokens != nil || inputPrice != nil || outputPrice != nil
            || tools != nil || vision != nil || reasoning != nil
    }
}

public enum GatewayModelCatalogue {
    public static func models(in body: GatewayJSON, wire: GatewayWireProtocol) -> [GatewayDiscoveredModel]? {
        let rows = body["data"]?.items ?? body["models"]?.items ?? body.items
        guard let rows else { return nil }
        var seen = Set<String>()
        var out: [GatewayDiscoveredModel] = []
        for row in rows {
            guard var model = parse(row) else { continue }
            if wire == .gemini, model.model.hasPrefix("models/") { model.model.removeFirst("models/".count) }
            if let methods = row["supportedGenerationMethods"]?.items?.compactMap(\.string),
               !methods.contains("generateContent") { continue }
            if !model.model.isEmpty, seen.insert(model.model).inserted { out.append(model) }
        }
        return out
    }

    static func parse(_ row: GatewayJSON) -> GatewayDiscoveredModel? {
        if let plain = row.string { return GatewayDiscoveredModel(model: plain) }
        let info = row["model_info"] ?? .object([])
        guard let id = row["id"]?.string ?? row["model_name"]?.string ?? row["name"]?.string ?? info["key"]?.string
        else { return nil }
        var model = GatewayDiscoveredModel(model: id)
        let name = row["display_name"]?.string ?? row["displayName"]?.string
            ?? (row["id"] != nil ? row["name"]?.string : nil)
        model.displayName = name.flatMap { $0 == id ? nil : $0 }

        let top = row["top_provider"] ?? .object([])
        model.contextWindow = positive(
            row["context_length"], row["context_window"], row["max_input_tokens"], info["max_input_tokens"],
            row["inputTokenLimit"], top["context_length"], row["max_model_len"], row["max_context_length"]
        )
        model.maxOutputTokens = positive(
            top["max_completion_tokens"], row["max_output_tokens"], info["max_output_tokens"],
            row["max_completion_tokens"], row["outputTokenLimit"], row["max_tokens"], info["max_tokens"]
        )

        let pricing = row["pricing"] ?? .object([])
        model.inputPrice = perMillion(pricing["prompt"]) ?? perMillion(row["input_cost_per_token"])
            ?? perMillion(info["input_cost_per_token"])
        model.outputPrice = perMillion(pricing["completion"]) ?? perMillion(row["output_cost_per_token"])
            ?? perMillion(info["output_cost_per_token"])
        model.cachedInputPrice = perMillion(pricing["input_cache_read"])
            ?? perMillion(row["cache_read_input_token_cost"]) ?? perMillion(info["cache_read_input_token_cost"])

        let parameters = Set((row["supported_parameters"]?.items ?? []).compactMap(\.string))
        let modalities = Set((row["architecture"]?["input_modalities"]?.items ?? []).compactMap(\.string))
        let capabilities = row["capabilities"] ?? .object([])
        func flag(_ keys: String...) -> Bool? {
            for key in keys {
                if let value = row[key]?.bool ?? info[key]?.bool ?? capabilities[key]?.bool
                    ?? capabilities[key]?["supported"]?.bool { return value }
            }
            return nil
        }
        let listed = !parameters.isEmpty
        model.tools = flag("supports_function_calling", "supports_tool_choice", "tools", "function_calling", "tool_use")
            ?? (listed ? parameters.contains("tools") : nil)
        model.parallelToolCalls = flag("supports_parallel_function_calling", "parallel_tool_calls")
            ?? (listed && parameters.contains("parallel_tool_calls") ? true : nil)
        model.vision = flag("supports_vision", "vision", "image_input")
            ?? (modalities.isEmpty ? nil : modalities.contains("image"))
        model.reasoning = flag("supports_reasoning", "thinking", "reasoning")
            ?? (listed ? parameters.contains("reasoning") || parameters.contains("include_reasoning")
                || parameters.contains("reasoning_effort") : nil)
        model.structuredOutput = flag("supports_response_schema", "structured_outputs", "structured_output")
            ?? (listed ? parameters.contains("structured_outputs") || parameters.contains("response_format") : nil)
        model.promptCaching = flag("supports_prompt_caching", "prompt_caching")
            ?? (model.cachedInputPrice.map { _ in true })
        return model
    }

    private static func positive(_ values: GatewayJSON?...) -> Int? {
        for value in values {
            if let number = value?.int ?? value?.string.flatMap(Int.init), number > 0 { return number }
        }
        return nil
    }

    private static func perMillion(_ value: GatewayJSON?) -> Double? {
        guard let perToken = value?.double ?? value?.string.flatMap(Double.init), perToken >= 0 else { return nil }
        return (perToken * 1_000_000 * 1_000_000).rounded() / 1_000_000
    }

    public static func apply(
        _ discovered: GatewayDiscoveredModel,
        to profile: inout GatewayModelProfile,
        wire: GatewayWireProtocol,
        at date: Date
    ) {
        if let name = discovered.displayName { profile.displayName = name }
        profile.set(\.contextWindow, discovered.contextWindow, from: .declared, at: date)
        profile.set(\.maxOutputTokens, discovered.maxOutputTokens, from: .declared, at: date)
        profile.set(\.inputPrice, discovered.inputPrice, from: .declared, at: date)
        profile.set(\.cachedInputPrice, discovered.cachedInputPrice, from: .declared, at: date)
        profile.set(\.outputPrice, discovered.outputPrice, from: .declared, at: date)
        profile.set(\.tools, discovered.tools, from: .declared, at: date)
        profile.set(\.parallelToolCalls, discovered.parallelToolCalls, from: .declared, at: date)
        profile.set(\.vision, discovered.vision, from: .declared, at: date)
        profile.set(\.structuredOutput, discovered.structuredOutput, from: .declared, at: date)
        profile.set(\.promptCaching, discovered.promptCaching, from: .declared, at: date)
        if let reasoning = discovered.reasoning {
            let control = reasoning ? GatewayReasoningControl(parameter: GatewayReasoningControl.parameter(for: wire)) : .none
            profile.set(\.reasoning, control, from: .declared, at: date)
        }
        fillFromTables(&profile, at: date)
    }

    public static func fillFromTables(_ profile: inout GatewayModelProfile, at date: Date) {
        guard !profile.isPriced, let price = tablePrice(for: profile.key.model) else { return }
        profile.set(\.inputPrice, price.input, from: .table, at: date)
        profile.set(\.cachedInputPrice, price.cacheRead, from: .table, at: date)
        profile.set(\.outputPrice, price.output, from: .table, at: date)
    }

    public static func tablePrice(for model: String) -> ModelPrice? {
        let bare = model.split(separator: "/").last.map(String.init) ?? model
        let families: [AgentKind] = bare.lowercased().contains("claude") ? [.claudeCode, .codex] : [.codex, .claudeCode]
        for family in families {
            if let price = ModelPrices.pricing(for: bare, provider: family)?.base { return price }
        }
        return nil
    }
}
