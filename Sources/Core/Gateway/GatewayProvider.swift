import Foundation

public enum GatewayWireProtocol: String, Codable, Sendable, CaseIterable, Identifiable {
    case openAIChat = "openai_chat"
    case openAIResponses = "openai_responses"
    case anthropicMessages = "anthropic_messages"
    case gemini

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .openAIChat: "OpenAI Chat Completions"
        case .openAIResponses: "OpenAI Responses"
        case .anthropicMessages: "Anthropic Messages"
        case .gemini: "Gemini"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAIChat, .openAIResponses: "https://api.openai.com/v1"
        case .anthropicMessages: "https://api.anthropic.com"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        }
    }
}

public enum GatewayAuthStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case automatic
    case bearer
    case apiKeyHeader = "x_api_key"
    case none

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .automatic: "The protocol's own"
        case .bearer: "Authorization: Bearer"
        case .apiKeyHeader: "x-api-key"
        case .none: "None, the headers carry it"
        }
    }
}

public struct GatewayHeader: Codable, Sendable, Hashable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct GatewayModelDefinition: Codable, Sendable, Hashable, Identifiable {
    public var model: String
    public var displayName: String
    public var contextWindow: Int?
    public var maxOutputTokens: Int?
    public var inputPrice: Double?
    public var cachedInputPrice: Double?
    public var outputPrice: Double?
    public var supportsTools: Bool
    public var supportsReasoning: Bool

    public var id: String { model }

    public init(
        model: String,
        displayName: String = "",
        contextWindow: Int? = nil,
        maxOutputTokens: Int? = nil,
        inputPrice: Double? = nil,
        cachedInputPrice: Double? = nil,
        outputPrice: Double? = nil,
        supportsTools: Bool = true,
        supportsReasoning: Bool = true
    ) {
        self.model = model
        self.displayName = displayName
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.inputPrice = inputPrice
        self.cachedInputPrice = cachedInputPrice
        self.outputPrice = outputPrice
        self.supportsTools = supportsTools
        self.supportsReasoning = supportsReasoning
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decode(String.self, forKey: .model)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        contextWindow = try container.decodeIfPresent(Int.self, forKey: .contextWindow)
        maxOutputTokens = try container.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        inputPrice = try container.decodeIfPresent(Double.self, forKey: .inputPrice)
        cachedInputPrice = try container.decodeIfPresent(Double.self, forKey: .cachedInputPrice)
        outputPrice = try container.decodeIfPresent(Double.self, forKey: .outputPrice)
        supportsTools = try container.decodeIfPresent(Bool.self, forKey: .supportsTools) ?? true
        supportsReasoning = try container.decodeIfPresent(Bool.self, forKey: .supportsReasoning) ?? true
    }

    public var isPriced: Bool { inputPrice != nil || outputPrice != nil }

    public var price: ModelPrice? {
        guard isPriced else { return nil }
        let input = inputPrice ?? 0
        return ModelPrice(
            input: input,
            cacheWriteShort: input,
            cacheWriteLong: input,
            cacheRead: cachedInputPrice ?? input,
            output: outputPrice ?? 0
        )
    }

    public var title: String { displayName.isEmpty ? model : displayName }
}

public struct GatewayProvider: Codable, Sendable, Hashable, Identifiable {
    public var id: GatewayProviderID
    public var displayName: String
    public var wire: GatewayWireProtocol
    public var baseURL: String
    public var apiKeyRef: String?
    public var authStyle: GatewayAuthStyle
    public var headers: [GatewayHeader]
    public var discoversModels: Bool
    public var models: [GatewayModelDefinition]
    public var discovered: [String]
    public var isEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case id, displayName, baseURL, apiKeyRef, authStyle, headers, discoversModels, models, discovered, isEnabled
        case wire = "protocol"
    }

    public init(
        id: GatewayProviderID,
        displayName: String,
        wire: GatewayWireProtocol,
        baseURL: String,
        apiKeyRef: String? = nil,
        authStyle: GatewayAuthStyle = .automatic,
        headers: [GatewayHeader] = [],
        discoversModels: Bool = true,
        models: [GatewayModelDefinition] = [],
        discovered: [String] = [],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.wire = wire
        self.baseURL = baseURL
        self.apiKeyRef = apiKeyRef
        self.authStyle = authStyle
        self.headers = headers
        self.discoversModels = discoversModels
        self.models = models
        self.discovered = discovered
        self.isEnabled = isEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(GatewayProviderID.self, forKey: .id)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        wire = try container.decode(GatewayWireProtocol.self, forKey: .wire)
        baseURL = try container.decode(String.self, forKey: .baseURL)
        apiKeyRef = try container.decodeIfPresent(String.self, forKey: .apiKeyRef)
        authStyle = try container.decodeIfPresent(GatewayAuthStyle.self, forKey: .authStyle) ?? .automatic
        headers = try container.decodeIfPresent([GatewayHeader].self, forKey: .headers) ?? []
        discoversModels = try container.decodeIfPresent(Bool.self, forKey: .discoversModels) ?? true
        models = try container.decodeIfPresent([GatewayModelDefinition].self, forKey: .models) ?? []
        discovered = try container.decodeIfPresent([String].self, forKey: .discovered) ?? []
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    public var title: String { displayName.isEmpty ? id.rawValue : displayName }

    public var trimmedBase: String {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    public var host: String {
        URL(string: trimmedBase)?.host() ?? trimmedBase
    }

    public var modelNames: [String] {
        var seen = Set<String>()
        return (models.map(\.model) + (discoversModels ? discovered : [])).filter { seen.insert($0).inserted }
    }

    public func definition(of model: String) -> GatewayModelDefinition? {
        models.first { $0.model == model }
    }

    public func completionURL(model: String, streams: Bool) -> URL? {
        let base = trimmedBase
        switch wire {
        case .openAIChat:
            return URL(string: base + "/chat/completions")
        case .openAIResponses:
            return URL(string: base + "/responses")
        case .anthropicMessages:
            return URL(string: base + (base.hasSuffix("/v1") ? "/messages" : "/v1/messages"))
        case .gemini:
            let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
            let method = streams ? "streamGenerateContent?alt=sse" : "generateContent"
            return URL(string: base + "/models/\(name):\(method)")
        }
    }

    public var modelsURL: URL? {
        let base = trimmedBase
        switch wire {
        case .openAIChat, .openAIResponses, .gemini:
            return URL(string: base + "/models")
        case .anthropicMessages:
            return URL(string: base + (base.hasSuffix("/v1") ? "/models" : "/v1/models"))
        }
    }

    public func requestHeaders(apiKey: String?) -> GatewayHTTPHeaders {
        var out = GatewayHTTPHeaders()
        if let apiKey, !apiKey.isEmpty {
            switch (authStyle, wire) {
            case (.none, _):
                break
            case (.bearer, _), (.automatic, .openAIChat), (.automatic, .openAIResponses):
                out["authorization"] = "Bearer \(apiKey)"
            case (.apiKeyHeader, _), (.automatic, .anthropicMessages):
                out["x-api-key"] = apiKey
            case (.automatic, .gemini):
                out["x-goog-api-key"] = apiKey
            }
        }
        if wire == .anthropicMessages { out["anthropic-version"] = "2023-06-01" }
        for header in headers where !header.name.isEmpty {
            out[header.name] = header.value
        }
        return out
    }

    public static func slug(for name: String, taken: Set<GatewayProviderID>) -> GatewayProviderID {
        let folded = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        var base = String(folded).split(separator: "-").joined(separator: "-")
        if base.isEmpty { base = "provider" }
        var candidate = GatewayProviderID(base)
        var suffix = 2
        while taken.contains(candidate) {
            candidate = GatewayProviderID("\(base)-\(suffix)")
            suffix += 1
        }
        return candidate
    }
}
