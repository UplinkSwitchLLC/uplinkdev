import Foundation

public enum GatewayFactSource: String, Codable, Sendable, CaseIterable {
    case table
    case declared
    case probed
    case learned
    case owner

    public var label: String {
        switch self {
        case .table: "the app's table"
        case .declared: "the provider"
        case .probed: "a probe"
        case .learned: "a response"
        case .owner: "you"
        }
    }

    var rank: Int {
        switch self {
        case .table: 0
        case .declared: 1
        case .probed, .learned: 2
        case .owner: 3
        }
    }
}

public struct GatewayFact<Value: Codable & Sendable & Hashable>: Codable, Sendable, Hashable {
    public var value: Value
    public var source: GatewayFactSource
    public var at: Date

    public init(_ value: Value, source: GatewayFactSource, at: Date) {
        self.value = value
        self.source = source
        self.at = at
    }
}

public enum GatewayTokenLimitParameter: String, Codable, Sendable, CaseIterable {
    case maxTokens = "max_tokens"
    case maxCompletionTokens = "max_completion_tokens"
    case maxOutputTokens = "max_output_tokens"
}

public enum GatewayToolCallChannel: String, Codable, Sendable, CaseIterable {
    case field
    case text

    public var label: String {
        switch self {
        case .field: "in the API's tool field"
        case .text: "written as text"
        }
    }
}

public struct GatewayReasoningControl: Codable, Sendable, Hashable {
    public var parameter: String?
    public var values: [String]

    public init(parameter: String?, values: [String] = []) {
        self.parameter = parameter
        self.values = values
    }

    public static let none = GatewayReasoningControl(parameter: nil)

    public var isSupported: Bool { parameter != nil }

    public static func parameter(for wire: GatewayWireProtocol) -> String {
        switch wire {
        case .openAIChat: "reasoning_effort"
        case .openAIResponses: "reasoning.effort"
        case .anthropicMessages: "thinking"
        case .gemini: "thinkingConfig"
        }
    }
}

public struct GatewayProfileKey: Codable, Sendable, Hashable, Comparable {
    public var provider: GatewayProviderID
    public var model: String

    public init(provider: GatewayProviderID, model: String) {
        self.provider = provider
        self.model = model
    }

    public var label: String { "\(provider.rawValue)/\(model)" }

    public static func < (lhs: GatewayProfileKey, rhs: GatewayProfileKey) -> Bool {
        lhs.label < rhs.label
    }
}

public struct GatewayModelProfile: Codable, Sendable, Hashable, Identifiable {
    public var key: GatewayProfileKey
    public var displayName: String?
    public var contextWindow: GatewayFact<Int>?
    public var maxOutputTokens: GatewayFact<Int>?
    public var inputPrice: GatewayFact<Double>?
    public var cachedInputPrice: GatewayFact<Double>?
    public var outputPrice: GatewayFact<Double>?
    public var tokenLimitParameter: GatewayFact<GatewayTokenLimitParameter>?
    public var tools: GatewayFact<Bool>?
    public var parallelToolCalls: GatewayFact<Bool>?
    public var toolCalls: GatewayFact<GatewayToolCallChannel>?
    public var vision: GatewayFact<Bool>?
    public var reasoning: GatewayFact<GatewayReasoningControl>?
    public var minimumOutputBudget: GatewayFact<Int>?
    public var structuredOutput: GatewayFact<Bool>?
    public var promptCaching: GatewayFact<Bool>?
    public var streamUsage: GatewayFact<Bool>?
    public var rateLimitHeaders: GatewayFact<[String]>?
    public var refusedParameters: GatewayFact<[String]>?
    public var probedAt: Date?

    public var id: GatewayProfileKey { key }

    public init(key: GatewayProfileKey) {
        self.key = key
    }

    @discardableResult
    public mutating func set<Value>(
        _ path: WritableKeyPath<GatewayModelProfile, GatewayFact<Value>?>,
        _ value: Value?,
        from source: GatewayFactSource,
        at date: Date
    ) -> Bool {
        guard let value else { return false }
        if let held = self[keyPath: path] {
            if held.source.rank > source.rank { return false }
            if held.value == value, held.source == source { return false }
        }
        self[keyPath: path] = GatewayFact(value, source: source, at: date)
        return true
    }

    public mutating func forgetOwnerEdit<Value>(_ path: WritableKeyPath<GatewayModelProfile, GatewayFact<Value>?>) {
        if self[keyPath: path]?.source == .owner { self[keyPath: path] = nil }
    }

    public var refused: Set<String> { Set(refusedParameters?.value ?? []) }

    public mutating func refuse(_ parameter: String, from source: GatewayFactSource, at date: Date) {
        var list = refusedParameters?.value ?? []
        guard !list.contains(parameter) else { return }
        list.append(parameter)
        if let held = refusedParameters, held.source.rank > source.rank {
            refusedParameters = GatewayFact(list, source: held.source, at: date)
        } else {
            refusedParameters = GatewayFact(list, source: source, at: date)
        }
    }

    public var isPriced: Bool { inputPrice != nil || outputPrice != nil }

    public func definition(over manual: GatewayModelDefinition?) -> GatewayModelDefinition {
        var out = manual ?? GatewayModelDefinition(model: key.model, displayName: displayName ?? "")
        if out.contextWindow == nil { out.contextWindow = contextWindow?.value }
        if out.maxOutputTokens == nil { out.maxOutputTokens = maxOutputTokens?.value }
        if !out.isPriced, isPriced {
            out.inputPrice = inputPrice?.value
            out.cachedInputPrice = cachedInputPrice?.value
            out.outputPrice = outputPrice?.value
        }
        if manual == nil {
            if let tools { out.supportsTools = tools.value }
            if let reasoning { out.supportsReasoning = reasoning.value.isSupported }
        }
        return out
    }
}
