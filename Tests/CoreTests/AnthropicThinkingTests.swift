import Foundation
import Testing
@testable import Core

@Suite("Anthropic thinking: adaptive with an effort, or a budget, by what the model takes")
struct AnthropicThinkingTests {
    static let tokiesRefusal =
        "claude-sonnet-5-5 requires adaptive thinking or thinking.type=between_tools; omit thinking or use one of those modes"

    static func request(_ model: String, effort: String? = "high", budget: Int? = nil, limit: Int = 28_096) -> GatewayCanonicalRequest {
        var request = GatewayCanonicalRequest(model: model)
        request.messages = [GatewayMessage(role: .user, parts: [.text("hi")])]
        request.reasoning = GatewayReasoning(effort: effort, budgetTokens: budget)
        request.maxOutputTokens = limit
        request.stream = true
        return request
    }

    static func enabledBody(model: String = "LLM", budget: Int = 24_000, limit: Int = 28_096) -> GatewayJSON {
        .fields([
            "model": .string(model),
            "max_tokens": .integer(limit),
            "messages": .array([.fields(["role": .string("user"), "content": .string("hi")])]),
            "thinking": .fields(["type": .string("enabled"), "budget_tokens": .integer(budget)]),
            "stream": .bool(true),
        ])
    }

    @Test(
        "the current Claude models take adaptive thinking",
        arguments: [
            "claude-sonnet-5-5", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5", "claude-fable-5-2", "claude-mythos-5-1",
            "claude-opus-4-8", "claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-5-5", "anthropic/claude-sonnet-5-5",
            "us.anthropic.claude-opus-4-7",
        ]
    )
    func adaptiveFamily(model: String) {
        #expect(AnthropicThinking.tableMode(model) == .adaptive)
    }

    @Test(
        "older Claude models keep a thinking budget",
        arguments: [
            "claude-haiku-4-5", "claude-haiku-4-5-20251001", "claude-sonnet-4-5", "claude-opus-4-5-20251101",
            "claude-opus-4-1", "claude-sonnet-4-20250514", "claude-3-7-sonnet-20250219", "claude-3-5-haiku-latest",
        ]
    )
    func budgetFamily(model: String) {
        #expect(AnthropicThinking.tableMode(model) == .budget)
    }

    @Test("a model the table does not know has no mode of its own", arguments: ["LLM", "kimi-k3.1-pro", "auto", "claude"])
    func unknownModel(model: String) {
        #expect(AnthropicThinking.tableMode(model) == nil)
        #expect(AnthropicThinking.mode(model: model, reasoning: nil) == nil)
    }

    @Test(
        "real alias ids are read with their context suffix, dotted or hyphenated, dated or not",
        arguments: [
            ("nghi/claude-opus-5.5[1m]", AnthropicThinkingMode?.some(.adaptive)),
            ("nghi/claude-opus-5.5", .adaptive),
            ("claude-opus-4-6[1m]", .adaptive),
            ("claude-opus-4-5-20251101", .budget),
            ("claude-haiku-4-5-20251001", .budget),
            ("claude-sonnet-4-6", .adaptive),
            ("claude-fable-5-2", .adaptive),
            ("claude-fable-5-2[1m]", .adaptive),
            ("claude-opus-5-5-max", .adaptive),
            ("claude-opus-5", .adaptive),
            ("anthropic/claude-sonnet-5.5", .adaptive),
            ("not-claude-like-3", nil),
            ("LLM", nil),
            ("kimi-k3.1-pro", nil),
        ]
    )
    func aliasIDs(model: String, mode: AnthropicThinkingMode?) {
        #expect(AnthropicThinking.tableMode(model) == mode)
    }

    @Test("the version is read next to the family, so a context suffix or a date never moves it")
    func versions() {
        #expect(AnthropicThinking.release(of: "claude-opus-4-6[1m]")?.minor == 6)
        #expect(AnthropicThinking.release(of: "nghi/claude-opus-5.5[1m]")?.major == 5)
        #expect(AnthropicThinking.release(of: "claude-sonnet-4-20250514")?.minor == 0)
    }

    static func fact(_ parameter: String?, _ source: GatewayFactSource) -> GatewayFact<GatewayReasoningControl> {
        GatewayFact(GatewayReasoningControl(parameter: parameter), source: source, at: Date())
    }

    @Test("a probed, learned or owner fact outranks the table, either way")
    func profileFirst() {
        for source in [GatewayFactSource.probed, .learned, .owner] {
            #expect(AnthropicThinking.mode(model: "LLM", reasoning: Self.fact(AnthropicThinking.effortParameter, source)) == .adaptive)
            #expect(AnthropicThinking.mode(model: "claude-sonnet-5-5", reasoning: Self.fact(AnthropicThinking.budgetParameter, source)) == .budget)
        }
        #expect(AnthropicThinking.mode(model: "claude-sonnet-5-5", reasoning: Self.fact(nil, .probed)) == .adaptive)
    }

    @Test("a catalogue's generic reasoning flag says nothing about the mode, so the table still decides")
    func declaredDoesNotDecide() {
        #expect(AnthropicThinking.mode(model: "claude-sonnet-5-5", reasoning: Self.fact(AnthropicThinking.budgetParameter, .declared)) == .adaptive)
        #expect(AnthropicThinking.mode(model: "LLM", reasoning: Self.fact(AnthropicThinking.effortParameter, .declared)) == nil)
    }

    @Test("an Orca-style catalogue entry with supports_reasoning true still sends claude-sonnet-5-5 adaptive")
    func catalogueEntry() {
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("orca"), model: "claude-sonnet-5-5"))
        var discovered = GatewayDiscoveredModel(model: "claude-sonnet-5-5")
        discovered.reasoning = true
        GatewayModelCatalogue.apply(discovered, to: &profile, wire: .anthropicMessages, at: Date())
        #expect(profile.reasoning?.value.parameter == AnthropicThinking.budgetParameter)
        let sent = GatewayAdaptation.apply(profile, to: Self.enabledBody(model: "claude-sonnet-5-5"), wire: .anthropicMessages)
        #expect(sent.body["thinking"] == .fields(["type": .string("adaptive")]))
        let adaptive = AnthropicMessagesCodec.encodeRequest(Self.request("claude-sonnet-5-5"), definition: nil).body
        #expect(GatewayAdaptation.apply(profile, to: adaptive, wire: .anthropicMessages).body["thinking"]?["type"]?.string == "adaptive")
    }

    static func adaptiveBody(model: String = "old", limit: Int, effort: String = "high") -> GatewayJSON {
        .fields([
            "model": .string(model),
            "max_tokens": .integer(limit),
            "messages": .array([]),
            "thinking": .fields(["type": .string("adaptive")]),
            "output_config": .fields(["effort": .string(effort)]),
        ])
    }

    @Test("adaptive to budget never raises the caller's limit: a budget that cannot fit is left out")
    func toBudgetKeepsLimit() throws {
        let small = try #require(AnthropicThinking.converting(Self.adaptiveBody(limit: 1_024), to: .budget))
        #expect(small["max_tokens"]?.int == 1_024)
        #expect(small["thinking"] == nil)
        #expect(small["output_config"] == nil)
        let tight = try #require(AnthropicThinking.converting(Self.adaptiveBody(limit: 1_500), to: .budget))
        #expect(tight["max_tokens"]?.int == 1_500)
        #expect(tight["thinking"]?["budget_tokens"]?.int == 1_024)
        let roomy = try #require(AnthropicThinking.converting(Self.adaptiveBody(limit: 64_000), to: .budget))
        #expect(roomy["thinking"]?["budget_tokens"]?.int == 24_000)
        #expect(roomy["max_tokens"]?.int == 64_000)
    }

    @Test("budget to adaptive keeps the caller's limit as it was")
    func toAdaptiveKeepsLimit() throws {
        let adaptive = try #require(AnthropicThinking.converting(Self.enabledBody(budget: 24_000, limit: 28_096), to: .adaptive))
        #expect(adaptive["max_tokens"]?.int == 28_096)
        #expect(adaptive["thinking"]?["budget_tokens"] == nil)
    }

    @Test("a profile clamp that lowers max_tokens under the budget refits the budget below it")
    func clampRefits() {
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "claude-haiku-4-5"))
        profile.set(\.maxOutputTokens, 8_192, from: .probed, at: Date())
        let sent = GatewayAdaptation.apply(profile, to: Self.enabledBody(model: "claude-haiku-4-5"), wire: .anthropicMessages)
        #expect(sent.body["max_tokens"]?.int == 8_192)
        let budget = sent.body["thinking"]?["budget_tokens"]?.int ?? .max
        #expect(budget < 8_192 && budget >= AnthropicMessagesCodec.minimumThinkingBudget)
        profile.set(\.maxOutputTokens, 1_000, from: .owner, at: Date())
        let none = GatewayAdaptation.apply(profile, to: Self.enabledBody(model: "claude-haiku-4-5"), wire: .anthropicMessages)
        #expect(none.body["max_tokens"]?.int == 1_000)
        #expect(none.body["thinking"] == nil)
    }

    @Test("a model that takes adaptive thinking is sent adaptive with the effort, and no budget")
    func encodesAdaptive() {
        let body = AnthropicMessagesCodec.encodeRequest(Self.request("claude-sonnet-5-5"), definition: nil).body
        #expect(body["thinking"] == .fields(["type": .string("adaptive")]))
        #expect(body["output_config"]?["effort"]?.string == "high")
        #expect(body["thinking"]?["budget_tokens"] == nil)
        #expect(body["max_tokens"]?.int == 28_096)
    }

    @Test("a budget with no effort becomes the nearest effort, and minimal becomes low")
    func adaptiveFromBudget() {
        let fromBudget = AnthropicMessagesCodec.encodeRequest(
            Self.request("claude-opus-5-5", effort: nil, budget: 10_000), definition: nil
        ).body
        #expect(fromBudget["output_config"]?["effort"]?.string == "medium")
        let minimal = AnthropicMessagesCodec.encodeRequest(Self.request("claude-opus-5-5", effort: "minimal"), definition: nil).body
        #expect(minimal["output_config"]?["effort"]?.string == "low")
        let off = AnthropicMessagesCodec.encodeRequest(Self.request("claude-opus-5-5", effort: "none"), definition: nil).body
        #expect(off["thinking"] == nil)
        #expect(off["output_config"] == nil)
    }

    @Test("an older model and an unknown one keep thinking enabled with a budget below max_tokens")
    func encodesBudget() {
        for model in ["claude-haiku-4-5", "LLM"] {
            let body = AnthropicMessagesCodec.encodeRequest(Self.request(model), definition: nil).body
            #expect(body["thinking"]?["type"]?.string == "enabled")
            #expect(body["thinking"]?["budget_tokens"]?.int == 24_000)
            #expect(body["output_config"] == nil)
            #expect((body["max_tokens"]?.int ?? 0) > 24_000)
        }
    }

    @Test("the built-in agent at effort high sends adaptive thinking at high to claude-sonnet-5-5")
    func nativeEffortHigh() {
        let settings = NativeTurnSettings(model: "claude-sonnet-5-5", system: "Be brief.", reasoning: GatewayReasoning(effort: "high"))
        let budget = settings.outputBudget
        #expect(budget.reasoning?.effort == "high")
        var conversation = NativeConversation()
        conversation.appendUser("Reply with the single word ok.")
        var request = conversation.request(model: settings.model, system: settings.system, tools: [], reasoning: budget.reasoning)
        request.maxOutputTokens = budget.maxTokens
        let body = AnthropicMessagesCodec.encodeRequest(request, definition: nil).body
        #expect(body["thinking"]?["type"]?.string == "adaptive")
        #expect(body["output_config"]?["effort"]?.string == "high")
    }

    @Test("halving the thinking budget after a reply that ran out lowers the effort sent with it")
    func raisedLowersEffort() throws {
        let first = NativeOutputBudget.initial(thinking: 24_000, ceiling: nil, effort: "high")
        let next = try #require(first.raised())
        #expect(next.thinkingBudget == 12_000)
        #expect(next.reasoning?.effort == "medium")
    }

    @Test("the gateway converts a body to the mode the target takes, and leaves an unknown model alone")
    func adaptationConverts() {
        let converted = GatewayAdaptation.apply(nil, to: Self.enabledBody(model: "claude-sonnet-5-5"), wire: .anthropicMessages, model: "claude-sonnet-5-5")
        #expect(converted.body["thinking"] == .fields(["type": .string("adaptive")]))
        #expect(converted.body["output_config"]?["effort"]?.string == "high")
        #expect(converted.notes.count == 1)
        let unknown = GatewayAdaptation.apply(nil, to: Self.enabledBody(), wire: .anthropicMessages, model: "LLM")
        #expect(unknown.body == Self.enabledBody())
        let chat = GatewayAdaptation.apply(nil, to: Self.enabledBody(), wire: .openAIChat, model: "claude-sonnet-5-5")
        #expect(chat.body == Self.enabledBody())
    }

    @Test("a 400 that asks for adaptive thinking is corrected to adaptive, and the profile learns it")
    func learnsAdaptive() throws {
        let body = Self.enabledBody()
        let correction = try #require(GatewayParameterRefusal.correction(
            status: 400, message: Self.tokiesRefusal, body: body, wire: .anthropicMessages
        ))
        #expect(correction.change == .thinking(.adaptive))
        let fixed = try #require(correction.applied(to: body))
        #expect(fixed["thinking"] == .fields(["type": .string("adaptive")]))
        #expect(fixed["output_config"]?["effort"]?.string == "high")
        #expect(fixed["max_tokens"]?.int == 28_096)

        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("orca"), model: "LLM"))
        correction.learn(into: &profile, at: Date(), source: .learned, sent: fixed)
        #expect(profile.reasoning?.value.parameter == AnthropicThinking.effortParameter)
        let later = GatewayAdaptation.apply(profile, to: body, wire: .anthropicMessages)
        #expect(later.body["thinking"] == .fields(["type": .string("adaptive")]))
        #expect(later.notes.contains { $0.contains("a response") })
    }

    @Test("a 400 refusing adaptive thinking is corrected to a budget that fits under max_tokens")
    func learnsBudget() throws {
        let body = GatewayJSON.fields([
            "model": .string("old"),
            "max_tokens": .integer(8_192),
            "messages": .array([]),
            "thinking": .fields(["type": .string("adaptive")]),
            "output_config": .fields(["effort": .string("high")]),
        ])
        let correction = try #require(GatewayParameterRefusal.correction(
            status: 400, message: "adaptive thinking is not supported on this model", body: body, wire: .anthropicMessages
        ))
        #expect(correction.change == .thinking(.budget))
        let fixed = try #require(correction.applied(to: body))
        #expect(fixed["thinking"]?["type"]?.string == "enabled")
        #expect(fixed["thinking"]?["budget_tokens"]?.int == 4_096)
        #expect(fixed["output_config"] == nil)
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "old"))
        correction.learn(into: &profile, at: Date(), source: .learned, sent: fixed)
        #expect(profile.reasoning?.value.parameter == AnthropicThinking.budgetParameter)
    }

    @Test("a refusal about something other than thinking is not read as one about thinking")
    func otherRefusals() {
        #expect(AnthropicThinking.refusedMode(status: 400, message: "max_tokens: must be at most 8192", body: Self.enabledBody()) == nil)
        #expect(AnthropicThinking.refusedMode(status: 500, message: Self.tokiesRefusal, body: Self.enabledBody()) == nil)
    }
}

@Suite("The gateway learns the thinking mode from a refusal, streamed or not")
struct AnthropicThinkingServiceTests {
    static let refusalJSON =
        #"{"type":"error","error":{"type":"invalid_request_error","message":"\#(AnthropicThinkingTests.tokiesRefusal)"}}"#

    static func run(refusing: @escaping @Sendable () -> MockReply) async throws {
        let upstream = try await MockUpstreamServer.start { request, _ in
            let body = GatewayJSON.parse(request.body)
            return body?["thinking"]?["type"]?.string == "enabled" ? refusing() : NativeUpstreamFailureTests.answer("ok")
        }
        defer { upstream.stop() }
        let orca = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: upstream.baseURL)
        let alias = GatewayModelAlias(alias: "LLM", primary: GatewayRouteTarget(provider: orca.id, model: "LLM"))
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [orca], aliases: [alias]))
        defer { service.stop() }

        var conversation = NativeConversation()
        conversation.appendUser("Reply with the single word ok.")
        var request = conversation.request(model: "LLM", system: "Be brief.", tools: [], reasoning: GatewayReasoning(effort: "high", budgetTokens: 24_000))
        request.maxOutputTokens = 28_096
        let body = AnthropicMessagesCodec.encodeRequest(request, definition: nil).body
        #expect(body["thinking"]?["type"]?.string == "enabled")

        let response = try await NativeUpstreamFailureTests.client(service).stream(body) { _ in }
        #expect(response.parts == [.text("ok")])
        #expect(upstream.requests.count == 2)
        let retried = try #require(GatewayJSON.parse(upstream.requests[1].body))
        #expect(retried["thinking"]?["type"]?.string == "adaptive")
        #expect(retried["output_config"]?["effort"]?.string == "high")
        let key = GatewayProfileKey(provider: orca.id, model: "LLM")
        await waitUntil("the corrected mode is learned") {
            service.profiles.snapshot[key]?.reasoning?.value.parameter == AnthropicThinking.effortParameter
        }

        _ = try await NativeUpstreamFailureTests.client(service).stream(body) { _ in }
        #expect(upstream.requests.count == 3, "the next request went out adaptive from the start")
    }

    @Test("a 400 naming thinking is corrected once and remembered")
    func jsonRefusal() async throws {
        try await Self.run { .json(400, Self.refusalJSON) }
    }

    @Test("the same refusal sent as the first event of a stream is corrected and remembered too")
    func streamedRefusal() async throws {
        try await Self.run { .stream("event: error\ndata: \(Self.refusalJSON)\n\n") }
    }

    static let adaptiveRefusal =
        #"{"type":"error","error":{"type":"invalid_request_error","message":"adaptive thinking is not supported on this model"}}"#

    @Test(
        "a route that refuses both forms keeps its profile, fails honestly with the second refusal, and is tried twice only",
        arguments: [false, true]
    )
    func refusesBoth(streamed: Bool) async throws {
        let upstream = try await MockUpstreamServer.start { request, _ in
            let body = GatewayJSON.parse(request.body)
            let text = body?["thinking"]?["type"]?.string == "enabled" ? Self.refusalJSON : Self.adaptiveRefusal
            return streamed ? .stream("event: error\ndata: \(text)\n\n") : .json(400, text)
        }
        defer { upstream.stop() }
        let orca = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: upstream.baseURL)
        let alias = GatewayModelAlias(alias: "LLM", primary: GatewayRouteTarget(provider: orca.id, model: "LLM"))
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [orca], aliases: [alias]))
        defer { service.stop() }
        var conversation = NativeConversation()
        conversation.appendUser("hi")
        var request = conversation.request(model: "LLM", system: "", tools: [], reasoning: GatewayReasoning(effort: "high", budgetTokens: 24_000))
        request.maxOutputTokens = 28_096
        let body = AnthropicMessagesCodec.encodeRequest(request, definition: nil).body

        for round in 1 ... 2 {
            let failure = await #expect(throws: NativeModelFailure.self) {
                _ = try await NativeUpstreamFailureTests.client(service).stream(body) { _ in }
            }
            #expect(failure?.status == 400)
            #expect(failure?.message == "adaptive thinking is not supported on this model")
            #expect(upstream.requests.count == round * 2)
            #expect(service.profiles.snapshot[GatewayProfileKey(provider: orca.id, model: "LLM")]?.reasoning == nil)
        }
    }
}
