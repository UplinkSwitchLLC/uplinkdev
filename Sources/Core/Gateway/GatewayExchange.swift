import Foundation

public enum GatewayRole: String, Sendable, Hashable {
    case system
    case user
    case assistant
}

public enum GatewayImageSource: Sendable, Hashable {
    case base64(mediaType: String, data: String)
    case url(String)
}

public enum GatewayToolKind: String, Sendable, Hashable {
    case function
    case custom
}

public enum GatewayPart: Sendable, Hashable {
    case text(String, cache: GatewayJSON? = nil)
    case image(GatewayImageSource, cache: GatewayJSON? = nil)
    case thinking(text: String, signature: String?, origin: GatewayWireProtocol)
    case redactedThinking(data: String, origin: GatewayWireProtocol)
    case toolCall(id: String, name: String, arguments: String, kind: GatewayToolKind = .function, cache: GatewayJSON? = nil)
    case toolResult(id: String, content: [GatewayPart], isError: Bool = false, kind: GatewayToolKind = .function, cache: GatewayJSON? = nil)
    case opaque(origin: GatewayWireProtocol, GatewayJSON)

    public var text: String? {
        if case .text(let value, _) = self { return value }
        return nil
    }

    public var isToolResult: Bool {
        if case .toolResult = self { return true }
        return false
    }

    public var isToolCall: Bool {
        if case .toolCall = self { return true }
        return false
    }
}

public struct GatewayMessage: Sendable, Hashable {
    public var role: GatewayRole
    public var parts: [GatewayPart]

    public init(role: GatewayRole, parts: [GatewayPart]) {
        self.role = role
        self.parts = parts
    }
}

public struct GatewayTool: Sendable, Hashable {
    public var name: String
    public var description: String?
    public var schema: GatewayJSON
    public var kind: GatewayToolKind
    public var strict: Bool?
    public var cache: GatewayJSON?

    public init(
        name: String,
        description: String? = nil,
        schema: GatewayJSON,
        kind: GatewayToolKind = .function,
        strict: Bool? = nil,
        cache: GatewayJSON? = nil
    ) {
        self.name = name
        self.description = description
        self.schema = schema
        self.kind = kind
        self.strict = strict
        self.cache = cache
    }

    public static let customInputSchema = GatewayJSON.fields([
        "type": .string("object"),
        "properties": .fields(["input": .fields(["type": .string("string")])]),
        "required": .array([.string("input")]),
    ])

    public static func customArguments(_ input: String) -> String {
        GatewayJSON.fields(["input": .string(input)]).text
    }

    public static func customInput(from arguments: String) -> String {
        GatewayJSON.parse(arguments)?["input"]?.string ?? arguments
    }
}

public enum GatewayToolChoice: Sendable, Hashable {
    case automatic
    case none
    case required
    case tool(String)
}

public struct GatewayReasoning: Sendable, Hashable {
    public var effort: String?
    public var budgetTokens: Int?
    public var summary: String?

    public init(effort: String? = nil, budgetTokens: Int? = nil, summary: String? = nil) {
        self.effort = effort
        self.budgetTokens = budgetTokens
        self.summary = summary
    }

    public static let efforts = ["minimal", "low", "medium", "high", "xhigh", "max"]

    public static func budget(forEffort effort: String) -> Int {
        switch effort.lowercased() {
        case "none", "off": 0
        case "minimal": 1_024
        case "low": 4_096
        case "medium": 10_000
        case "high": 24_000
        default: 32_000
        }
    }

    public static func effort(forBudget budget: Int) -> String {
        switch budget {
        case ..<2_048: "minimal"
        case ..<8_192: "low"
        case ..<16_384: "medium"
        default: "high"
        }
    }
}

public struct GatewayCanonicalRequest: Sendable, Hashable {
    public var model: String
    public var system: [GatewayPart]
    public var messages: [GatewayMessage]
    public var tools: [GatewayTool]
    public var toolChoice: GatewayToolChoice?
    public var parallelToolCalls: Bool?
    public var maxOutputTokens: Int?
    public var temperature: Double?
    public var topP: Double?
    public var stop: [String]
    public var reasoning: GatewayReasoning?
    public var stream: Bool
    public var notes: [String]

    public init(
        model: String,
        system: [GatewayPart] = [],
        messages: [GatewayMessage] = [],
        tools: [GatewayTool] = [],
        toolChoice: GatewayToolChoice? = nil,
        parallelToolCalls: Bool? = nil,
        maxOutputTokens: Int? = nil,
        temperature: Double? = nil,
        topP: Double? = nil,
        stop: [String] = [],
        reasoning: GatewayReasoning? = nil,
        stream: Bool = false,
        notes: [String] = []
    ) {
        self.model = model
        self.system = system
        self.messages = messages
        self.tools = tools
        self.toolChoice = toolChoice
        self.parallelToolCalls = parallelToolCalls
        self.maxOutputTokens = maxOutputTokens
        self.temperature = temperature
        self.topP = topP
        self.stop = stop
        self.reasoning = reasoning
        self.stream = stream
        self.notes = notes
    }

    public var customToolNames: Set<String> {
        Set(tools.filter { $0.kind == .custom }.map(\.name))
    }
}

public struct GatewayUsage: Sendable, Hashable {
    public var freshInput: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    public var output: Int
    public var reasoning: Int

    public init(freshInput: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, output: Int = 0, reasoning: Int = 0) {
        self.freshInput = freshInput
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.output = output
        self.reasoning = reasoning
    }

    public var inputTokens: Int { freshInput + cacheRead + cacheWrite }

    public var cachedInputTokens: Int { cacheRead }

    public var outputTokens: Int { output }

    public var isEmpty: Bool { inputTokens == 0 && output == 0 }

    public var cacheHitRate: Double? {
        inputTokens > 0 ? Double(cacheRead) / Double(inputTokens) : nil
    }

    public var tokenUsage: TokenUsage {
        TokenUsage(freshInput: freshInput, cacheRead: cacheRead, cacheWriteShort: cacheWrite, output: output)
    }

    public func merging(_ later: GatewayUsage) -> GatewayUsage {
        GatewayUsage(
            freshInput: later.inputTokens > 0 ? later.freshInput : freshInput,
            cacheRead: later.inputTokens > 0 ? later.cacheRead : cacheRead,
            cacheWrite: later.inputTokens > 0 ? later.cacheWrite : cacheWrite,
            output: max(output, later.output),
            reasoning: max(reasoning, later.reasoning)
        )
    }
}

public enum GatewayStopReason: Sendable, Hashable {
    case endTurn
    case maxTokens
    case toolUse
    case stopSequence(String?)
    case refusal
    case other(String)
}

public struct GatewayCanonicalResponse: Sendable, Hashable {
    public var id: String
    public var model: String
    public var parts: [GatewayPart]
    public var stop: GatewayStopReason
    public var usage: GatewayUsage

    public init(id: String, model: String, parts: [GatewayPart], stop: GatewayStopReason, usage: GatewayUsage) {
        self.id = id
        self.model = model
        self.parts = parts
        self.stop = stop
        self.usage = usage
    }
}

public enum GatewayStreamEvent: Sendable, Hashable {
    case start(id: String, model: String)
    case textDelta(String)
    case thinkingDelta(String)
    case thinkingSignature(String)
    case redactedThinking(String)
    case toolCallStart(index: Int, id: String, name: String)
    case toolCallDelta(index: Int, arguments: String)
    case usage(GatewayUsage)
    case finish(GatewayStopReason)
    case failure(status: Int, kind: String, message: String)
}

public struct GatewayUpstreamError: Sendable, Hashable {
    public var status: Int
    public var kind: String
    public var message: String

    public init(status: Int, kind: String, message: String) {
        self.status = status
        self.kind = kind
        self.message = message
    }
}

public enum GatewayTranslationError: Error, Equatable, Sendable {
    case invalidJSON
    case missing(String)
    case unsupported(String)

    public var message: String {
        switch self {
        case .invalidJSON: "The request body is not valid JSON."
        case .missing(let field): "The request has no \(field)."
        case .unsupported(let what): what
        }
    }
}

public protocol GatewayStreamDecoder: Sendable {
    mutating func decode(_ event: ServerSentEvent) -> [GatewayStreamEvent]
    mutating func finish() -> [GatewayStreamEvent]
}

public protocol GatewayStreamEncoder: Sendable {
    mutating func encode(_ event: GatewayStreamEvent) -> [ServerSentEvent]
    mutating func finish() -> [ServerSentEvent]
}

public struct GatewayResponseAssembler: Sendable {
    private var id = ""
    private var model = ""
    private var parts: [GatewayPart] = []
    private var text = ""
    private var thinking = ""
    private var signature: String?
    private var calls: [Int: (id: String, name: String, arguments: String)] = [:]
    private var order: [Int] = []
    private var usage = GatewayUsage()
    private var stop: GatewayStopReason = .endTurn
    private let origin: GatewayWireProtocol
    private let customTools: Set<String>

    public private(set) var failure: GatewayUpstreamError?

    public init(origin: GatewayWireProtocol, customTools: Set<String> = []) {
        self.origin = origin
        self.customTools = customTools
    }

    public var currentUsage: GatewayUsage { usage }

    public mutating func add(_ event: GatewayStreamEvent) {
        switch event {
        case .start(let id, let model):
            self.id = id
            self.model = model
        case .textDelta(let delta):
            flushThinking()
            text += delta
        case .thinkingDelta(let delta):
            flushText()
            thinking += delta
        case .thinkingSignature(let value):
            flushText()
            signature = (signature ?? "") + value
        case .redactedThinking(let data):
            flushText()
            flushThinking()
            parts.append(.redactedThinking(data: data, origin: origin))
        case .toolCallStart(let index, let id, let name):
            flushText()
            flushThinking()
            if calls[index] == nil { order.append(index) }
            calls[index] = (id, name, calls[index]?.arguments ?? "")
        case .toolCallDelta(let index, let arguments):
            if calls[index] == nil {
                order.append(index)
                calls[index] = ("", "", "")
            }
            calls[index]?.arguments += arguments
        case .usage(let later):
            usage = usage.merging(later)
        case .finish(let reason):
            stop = reason
        case .failure(let status, let kind, let message):
            failure = GatewayUpstreamError(status: status, kind: kind, message: message)
        }
    }

    private mutating func flushText() {
        guard !text.isEmpty else { return }
        parts.append(.text(text))
        text = ""
    }

    private mutating func flushThinking() {
        guard !thinking.isEmpty || signature != nil else { return }
        parts.append(.thinking(text: thinking, signature: signature, origin: origin))
        thinking = ""
        signature = nil
    }

    public mutating func response() -> GatewayCanonicalResponse {
        flushThinking()
        flushText()
        var all = parts
        for index in order {
            guard let call = calls[index] else { continue }
            all.append(.toolCall(
                id: call.id,
                name: call.name,
                arguments: call.arguments.isEmpty ? "{}" : call.arguments,
                kind: customTools.contains(call.name) ? .custom : .function
            ))
        }
        return GatewayCanonicalResponse(id: id, model: model, parts: all, stop: stop, usage: usage)
    }

    public static func events(for response: GatewayCanonicalResponse) -> [GatewayStreamEvent] {
        var events: [GatewayStreamEvent] = [.start(id: response.id, model: response.model)]
        var toolIndex = 0
        for part in response.parts {
            switch part {
            case .text(let value, _):
                events.append(.textDelta(value))
            case .thinking(let text, let signature, _):
                if !text.isEmpty { events.append(.thinkingDelta(text)) }
                if let signature { events.append(.thinkingSignature(signature)) }
            case .redactedThinking(let data, _):
                events.append(.redactedThinking(data))
            case .toolCall(let id, let name, let arguments, _, _):
                events.append(.toolCallStart(index: toolIndex, id: id, name: name))
                events.append(.toolCallDelta(index: toolIndex, arguments: arguments))
                toolIndex += 1
            case .image, .toolResult, .opaque:
                break
            }
        }
        events.append(.usage(response.usage))
        events.append(.finish(response.stop))
        return events
    }
}

public enum GatewayIdentifiers {
    public static func random(_ prefix: String, length: Int = 24) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var generator = SystemRandomNumberGenerator()
        return prefix + String((0 ..< length).map { _ in alphabet.randomElement(using: &generator) ?? "a" })
    }
}
