import Foundation

public enum GatewayCodecs {
    public static func client(_ wire: GatewayWireProtocol) -> (any GatewayClientCodec.Type)? {
        switch wire {
        case .openAIChat: OpenAIChatCodec.self
        case .openAIResponses: OpenAIResponsesCodec.self
        case .anthropicMessages: AnthropicMessagesCodec.self
        case .gemini: nil
        }
    }

    public static func upstream(_ wire: GatewayWireProtocol) -> any GatewayUpstreamCodec.Type {
        switch wire {
        case .openAIChat: OpenAIChatCodec.self
        case .openAIResponses: OpenAIResponsesCodec.self
        case .anthropicMessages: AnthropicMessagesCodec.self
        case .gemini: GeminiCodec.self
        }
    }

    public static func applying(effort: String, to body: GatewayJSON, wire: GatewayWireProtocol) -> GatewayJSON {
        switch wire {
        case .openAIChat:
            body.setting("reasoning_effort", to: .string(effort))
        case .openAIResponses:
            body.setting("reasoning", to: (body["reasoning"] ?? .object([])).setting("effort", to: .string(effort)))
        case .anthropicMessages:
            body.setting("output_config", to: (body["output_config"] ?? .object([])).setting("effort", to: .string(effort)))
        case .gemini:
            body
        }
    }
}

struct GatewayStreamMeter: Sendable {
    private(set) var usage = GatewayUsage()
    private(set) var firstToken: ContinuousClock.Instant?
    private(set) var failure: GatewayUpstreamError?
    private(set) var stop: GatewayStopReason?

    mutating func add(_ events: [GatewayStreamEvent], at instant: ContinuousClock.Instant) {
        for event in events {
            switch event {
            case .textDelta, .thinkingDelta, .toolCallStart, .redactedThinking:
                if firstToken == nil { firstToken = instant }
            case .usage(let later):
                usage = usage.merging(later)
            case .finish(let reason):
                stop = reason
            case .failure(let status, let kind, let message):
                failure = GatewayUpstreamError(status: status, kind: kind, message: message)
            case .start, .toolCallDelta, .thinkingSignature:
                break
            }
        }
    }
}

public actor GatewaySpend {
    private var ledger: GatewayBudgetLedger
    private var held: [GatewayRequestID: (key: String, day: String, amount: Double)] = [:]
    private let persist: @Sendable (GatewayBudgetLedger) async -> Void
    private let persistAfter: Duration
    private var unsaved = false
    private var saving: Task<Void, Never>?

    public static let forgets: @Sendable (GatewayBudgetLedger) async -> Void = { _ in }
    public static let defaultPersistAfter = Duration.seconds(2)

    public init(
        ledger: GatewayBudgetLedger = .init(),
        persistAfter: Duration = GatewaySpend.defaultPersistAfter,
        persist: @escaping @Sendable (GatewayBudgetLedger) async -> Void = GatewaySpend.forgets
    ) {
        self.ledger = ledger
        self.persistAfter = persistAfter
        self.persist = persist
    }

    public static func stored(in store: Store) async -> GatewaySpend {
        let ledger = GatewayBudgetLedger.decode(try? await store.setting(GatewayBudgetLedger.settingKey))
        return GatewaySpend(ledger: ledger) { ledger in
            try? await store.setSetting(GatewayBudgetLedger.settingKey, ledger.encoded())
        }
    }

    public func verdict(for caller: GatewayCaller, limits: GatewayBudgetLimits, day: String) -> GatewayBudgetVerdict {
        GatewayBudget.verdict(for: caller, limits: limits, ledger: ledger, day: day)
    }

    public func admit(
        _ request: GatewayRequestID,
        for caller: GatewayCaller,
        limits: GatewayBudgetLimits,
        day: String,
        holding amount: Double
    ) -> GatewayBudgetVerdict {
        var counted = ledger
        for hold in held.values { counted.add(hold.amount, to: hold.key, on: hold.day) }
        let verdict = GatewayBudget.verdict(for: caller, limits: limits, ledger: counted, day: day)
        if verdict.isAllowed { held[request] = (caller.ledgerKey, day, max(amount, 0)) }
        return verdict
    }

    public func settle(_ request: GatewayRequestID, cost: Double, to caller: GatewayCaller, day: String) async {
        held[request] = nil
        await charge(cost, to: caller, day: day)
    }

    public var heldRequests: Int { held.count }

    public func charge(_ cost: Double, to caller: GatewayCaller, day: String) async {
        guard cost > 0 else { return }
        ledger.add(cost, to: caller.ledgerKey, on: day)
        unsaved = true
        guard saving == nil else { return }
        let delay = persistAfter
        saving = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self.save()
        }
    }

    public func flush() async {
        saving?.cancel()
        await save()
    }

    private func save() async {
        saving = nil
        guard unsaved else { return }
        unsaved = false
        await persist(ledger)
    }

    public var hasUnsavedSpend: Bool { unsaved }

    public func snapshot() -> GatewayBudgetLedger {
        ledger
    }
}
