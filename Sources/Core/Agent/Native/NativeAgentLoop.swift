import Foundation
import Synchronization

public struct NativeTurnSettings: Sendable {
    public var model: String
    public var system: String
    public var reasoning: GatewayReasoning?
    public var maxRounds: Int
    public var permissionMode: PermissionMode
    public var price: ModelPrice?
    public var maxOutputTokens: Int?
    public var outputCeiling: Int?
    public var contextWindow: Int?

    public init(
        model: String,
        system: String,
        reasoning: GatewayReasoning? = nil,
        maxRounds: Int = NativeRoundLimit.defaultLimit,
        permissionMode: PermissionMode = .bypassPermissions,
        price: ModelPrice? = nil,
        maxOutputTokens: Int? = nil,
        outputCeiling: Int? = nil,
        contextWindow: Int? = nil
    ) {
        self.model = model
        self.system = system
        self.reasoning = reasoning
        self.maxRounds = maxRounds
        self.permissionMode = permissionMode
        self.price = price
        self.maxOutputTokens = maxOutputTokens
        self.outputCeiling = outputCeiling
        self.contextWindow = contextWindow
    }

    public var outputBudget: NativeOutputBudget {
        let wanted = reasoning.map { $0.budgetTokens ?? $0.effort.map(GatewayReasoning.budget(forEffort:)) ?? 0 } ?? 0
        return NativeOutputBudget.initial(
            thinking: wanted, ceiling: outputCeiling, requested: maxOutputTokens, effort: reasoning?.effort
        )
    }
}

public enum NativeApproval: Sendable, Hashable {
    case allow
    case deny(String)
}

public enum NativeTurnEnding: Sendable, Hashable {
    case finished
    case roundLimit
    case cancelled
    case failed(String)
}

public struct NativeTurnReport: Sendable {
    public var ending: NativeTurnEnding
    public var usage: AgentUsage
    public var rounds: Int
    public var requests: Int
    public var finalText: String
    public var stopReason: String?
    public var durationMS: Int
    public var conversation: NativeConversation
}

public struct NativeAgentLoop: Sendable {
    public let client: NativeModelClient
    public let toolbox: NativeToolbox
    public let transcript: NativeTranscript
    public let settings: NativeTurnSettings
    public let emit: @Sendable (AgentEvent) async -> Void
    public let approve: @Sendable (NativeToolCall, JSONValue) async -> NativeApproval
    public let notify: @Sendable (NativeNotice) async -> Void

    public init(
        client: NativeModelClient,
        toolbox: NativeToolbox,
        transcript: NativeTranscript,
        settings: NativeTurnSettings,
        emit: @escaping @Sendable (AgentEvent) async -> Void,
        approve: @escaping @Sendable (NativeToolCall, JSONValue) async -> NativeApproval,
        notify: @escaping @Sendable (NativeNotice) async -> Void = NativeAgentLoop.ignoreNotice
    ) {
        self.client = client
        self.toolbox = toolbox
        self.transcript = transcript
        self.settings = settings
        self.emit = emit
        self.approve = approve
        self.notify = notify
    }

    public static let ignoreNotice: @Sendable (NativeNotice) async -> Void = { _ in }

    public func body(for conversation: NativeConversation) -> GatewayJSON {
        body(for: conversation, budget: settings.outputBudget)
    }

    public func body(for conversation: NativeConversation, budget: NativeOutputBudget) -> GatewayJSON {
        var request = conversation.request(
            model: settings.model, system: settings.system, tools: toolbox.definitions, reasoning: budget.reasoning
        )
        request.maxOutputTokens = budget.maxTokens
        return AnthropicMessagesCodec.encodeRequest(request, definition: nil).body
    }

    public func run(_ start: NativeConversation, tools: Bool = true) async -> NativeTurnReport {
        let began = ContinuousClock.now
        var conversation = start
        var usage = AgentUsage()
        var rounds = 0
        var requests = 0
        var finalText = ""
        var budget = settings.outputBudget
        var warnedAboutContext = false
        func report(_ ending: NativeTurnEnding, stop: String? = nil) -> NativeTurnReport {
            let milliseconds = Int(began.duration(to: .now) / .milliseconds(1))
            return NativeTurnReport(
                ending: ending, usage: usage, rounds: rounds, requests: requests, finalText: finalText, stopReason: stop,
                durationMS: milliseconds, conversation: conversation
            )
        }

        while true {
            if Task.isCancelled { return report(.cancelled) }
            if rounds >= settings.maxRounds { return report(.roundLimit) }
            rounds += 1
            var retried = false
            var response: GatewayCanonicalResponse
            var round: AgentUsage
            while true {
                let tally = NativeStreamTally()
                requests += 1
                do {
                    response = try await client.stream(body(for: conversation, budget: budget)) { event in
                        if let delta = tally.take(event) { await emit(.streamDelta(delta)) }
                    }
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        if let partial = tally.partial {
                            await emit(transcript.text(partial.text, messageKey: partial.messageKey, usage: usage))
                            conversation.appendAssistant([.text(partial.text)])
                        }
                        return report(.cancelled)
                    }
                    return report(.failed(NativeContextGauge.failure(error.readableMessage)))
                }
                round = AgentUsage(
                    inputTokens: response.usage.freshInput,
                    outputTokens: response.usage.output,
                    cacheReadTokens: response.usage.cacheRead,
                    cacheCreationTokens: response.usage.cacheWrite,
                    thinkingTokens: response.usage.reasoning
                )
                round.costUSD = settings.price?.cost(of: response.usage.tokenUsage).total ?? 0
                usage.add(round)
                if !warnedAboutContext,
                   let warning = NativeContextGauge.warning(used: NativeContextGauge.used(response.usage), window: settings.contextWindow) {
                    warnedAboutContext = true
                    await notify(NativeNotice(.context, warning))
                }

                let shape = NativeReplyShape(response)
                guard shape != .complete else { break }
                let next = retried ? nil : shape.retryBudget(after: budget, response: response)
                if let next {
                    retried = true
                    await notify(NativeNotice(.retry, shape.retrySentence(from: budget, to: next, response: response)))
                    budget = next
                    continue
                }
                guard shape == .cutText else {
                    return report(.failed(shape.endingSentence(budget: budget, retried: retried)), stop: Self.wireStop(response.stop))
                }
                await record(response, round: round, conversation: &conversation, finalText: &finalText)
                return report(.failed(shape.endingSentence(budget: budget, retried: retried)), stop: Self.wireStop(response.stop))
            }

            let calls = await record(response, round: round, conversation: &conversation, finalText: &finalText)

            guard tools, !calls.isEmpty else {
                return report(.finished, stop: Self.wireStop(response.stop))
            }
            let results = await run(calls)
            conversation.appendResults(results)
        }
    }

    @discardableResult
    private func record(
        _ response: GatewayCanonicalResponse, round: AgentUsage, conversation: inout NativeConversation, finalText: inout String
    ) async -> [NativeToolCall] {
        let messageKey = response.id.isEmpty ? GatewayIdentifiers.random("msg_") : response.id
        var calls: [NativeToolCall] = []
        var texts: [String] = []
        for part in response.parts {
            switch part {
            case .text(let text, _):
                texts.append(text)
                await emit(transcript.text(text, messageKey: messageKey, usage: round))
            case .thinking(let text, let signature, _):
                await emit(transcript.thinking(text, signature: signature, messageKey: messageKey, usage: round))
            case .redactedThinking(let data, _):
                await emit(transcript.redactedThinking(data, messageKey: messageKey, usage: round))
            case .toolCall(let key, let name, let arguments, _, _):
                let call = NativeToolCall(callKey: key, name: name, arguments: arguments)
                calls.append(call)
                await emit(transcript.toolUse(
                    call, input: toolbox.transcriptInput(for: call), messageKey: messageKey, usage: round
                ))
            case .image, .toolResult, .opaque:
                continue
            }
        }
        conversation.appendAssistant(response.parts)
        if !texts.isEmpty { finalText = texts.joined(separator: "\n\n") }
        return calls
    }

    func run(_ calls: [NativeToolCall]) async -> [(callKey: String, outcome: NativeToolOutcome)] {
        var outcomes = [NativeToolOutcome?](repeating: nil, count: calls.count)
        for batch in NativeToolSchedule.batches(calls, mode: settings.permissionMode, scope: toolbox.scope) {
            if batch.count == 1, let index = batch.first {
                let outcome = Task.isCancelled ? Self.stopped : await settle(calls[index])
                outcomes[index] = outcome
                await emit(transcript.toolResult(calls[index].callKey, outcome: outcome))
                continue
            }
            let settled = await withTaskGroup(of: (Int, NativeToolOutcome).self) { group in
                for index in batch {
                    let call = calls[index]
                    group.addTask { (index, Task.isCancelled ? Self.stopped : await settle(call)) }
                }
                var collected: [Int: NativeToolOutcome] = [:]
                for await (index, outcome) in group { collected[index] = outcome }
                return collected
            }
            for index in batch {
                let outcome = Task.isCancelled ? Self.stopped : settled[index] ?? Self.stopped
                outcomes[index] = outcome
                await emit(transcript.toolResult(calls[index].callKey, outcome: outcome))
            }
        }
        return zip(calls, outcomes).map { call, outcome in (call.callKey, outcome ?? Self.stopped) }
    }

    private func settle(_ call: NativeToolCall) async -> NativeToolOutcome {
        var verdict = NativeToolPolicy.Verdict.run
        if let kind = call.kind { verdict = await toolbox.verdict(for: kind, mode: settings.permissionMode) }
        switch verdict {
        case .run:
            return await toolbox.run(call)
        case .refuse(let sentence):
            return .refused(sentence)
        case .ask:
            switch await approve(call, toolbox.transcriptInput(for: call)) {
            case .allow:
                if Task.isCancelled { return Self.stopped }
                return await toolbox.run(call)
            case .deny(let sentence):
                if Task.isCancelled { return Self.stopped }
                return .refused(sentence)
            }
        }
    }

    static let stopped = NativeToolOutcome(text: NativeToolOutcome.cancelledText, isError: true, refusal: .stopped)

    static func wireStop(_ stop: GatewayStopReason) -> String {
        AnthropicMessagesCodec.wireStopReason(stop).reason
    }
}

private extension AgentUsage {
    mutating func add(_ other: AgentUsage) {
        inputTokens += other.inputTokens
        outputTokens += other.outputTokens
        cacheReadTokens += other.cacheReadTokens
        cacheCreationTokens += other.cacheCreationTokens
        thinkingTokens += other.thinkingTokens
        costUSD += other.costUSD
    }
}

final class NativeStreamTally: Sendable {
    struct Partial: Sendable {
        var text: String
        var messageKey: String
    }

    private struct State {
        var messageKey = ""
        var text = ""
    }

    private let state = Mutex(State())

    var partial: Partial? {
        state.withLock { state in
            state.text.isEmpty ? nil : Partial(
                text: state.text, messageKey: state.messageKey.isEmpty ? GatewayIdentifiers.random("msg_") : state.messageKey
            )
        }
    }

    func take(_ event: GatewayStreamEvent) -> StreamDelta? {
        switch event {
        case .start(let key, _):
            state.withLock { $0.messageKey = key }
            return nil
        case .textDelta(let text):
            state.withLock { $0.text += text }
            return .text(text)
        case .thinkingDelta(let text):
            return .thinking(text)
        case .toolCallStart(_, _, let name):
            return .toolName(name)
        case .toolCallDelta(_, let arguments):
            return .toolInput(arguments)
        case .thinkingSignature, .redactedThinking, .usage, .finish, .failure:
            return nil
        }
    }
}
