import Foundation
import Testing
@testable import Core

@Suite("Correcting a request from what the provider said", .tags(.agentProtocol))
struct GatewayParameterRefusalTests {
    private func body(_ text: String) throws -> GatewayJSON {
        try #require(GatewayJSON.parse(text))
    }

    @Test("OpenAI: max_tokens refused in favour of max_completion_tokens is renamed")
    func openAIRename() throws {
        let sent = try body(#"{"model":"o","messages":[],"max_tokens":16}"#)
        let said = "Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."
        let correction = try #require(GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .openAIChat))
        #expect(correction.change == .rename(to: "max_completion_tokens"))
        #expect(correction.applied(to: sent)?.text == #"{"model":"o","messages":[],"max_completion_tokens":16}"#)
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "o"))
        correction.learn(into: &profile, at: Date())
        #expect(profile.tokenLimitParameter?.value == .maxCompletionTokens)
        #expect(profile.tokenLimitParameter?.source == .learned)
    }

    @Test("OpenAI: a temperature only the default is allowed for is left out, and remembered")
    func temperatureDefaultOnly() throws {
        let sent = try body(#"{"model":"o","messages":[],"temperature":0.2}"#)
        let said = "Unsupported value: 'temperature' does not support 0.2 with this model. Only the default (1) value is supported."
        let correction = try #require(GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .openAIChat))
        #expect(correction.parameter == "temperature")
        #expect(correction.change == .remove)
        #expect(correction.learns)
        #expect(correction.applied(to: sent)?.text == #"{"model":"o","messages":[]}"#)
    }

    @Test("the local proxy: an output limit out of range is lowered to the bound it names, though it calls the field max_output_tokens")
    func proxyRange() throws {
        let sent = try body(#"{"model":"deepseek-v4.1-flash","messages":[],"max_tokens":999999}"#)
        let said = #"max_output_tokens must be an integer between 1 and 131072. {"error":{"param":"max_output_tokens"}}"#
        let correction = try #require(GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .openAIChat))
        #expect(correction.parameter == "max_tokens")
        #expect(correction.change == .clamp(131_072))
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "m"))
        correction.learn(into: &profile, at: Date())
        #expect(profile.maxOutputTokens?.value == 131_072)
    }

    @Test("DeepSeek and OpenAI phrasings of the same range are read too", arguments: [
        ("Invalid max_tokens value, the valid range of max_tokens is [1, 8192]", 8_192),
        ("max_tokens is too large: 100000. This model supports at most 16384 completion tokens, whereas you provided 100000.", 16_384),
        ("max_tokens: Input should be less than or equal to 64000", 64_000),
    ])
    func ranges(said: String, bound: Int) throws {
        let sent = try body(#"{"model":"m","messages":[],"max_tokens":100000}"#)
        let correction = GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .openAIChat)
        #expect(correction?.change == .clamp(bound))
    }

    @Test("Anthropic: a model that takes no effort parameter has output_config.effort left out, and the empty object with it")
    func anthropicEffort() throws {
        let sent = try body(#"{"model":"claude-haiku-4-5-20251001","max_tokens":16,"output_config":{"effort":"low"},"messages":[]}"#)
        let said = "This model does not support the effort parameter."
        let correction = try #require(GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .anthropicMessages))
        #expect(correction.parameter == "output_config.effort")
        #expect(correction.applied(to: sent)?.text == #"{"model":"claude-haiku-4-5-20251001","max_tokens":16,"messages":[]}"#)
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "m"))
        correction.learn(into: &profile, at: Date())
        #expect(profile.refused == ["output_config.effort"])
        #expect(profile.reasoning?.value == GatewayReasoningControl.none)
    }

    @Test("the local proxy: an effort level it does not know becomes the nearest level it lists, for this request only")
    func effortLevels() throws {
        let sent = try body(#"{"model":"gpt-6-luna","messages":[],"reasoning_effort":"minimal"}"#)
        let said = #"level "minimal" not supported, valid levels: low, medium, high, xhigh, max"#
        let correction = try #require(GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .openAIChat))
        #expect(correction.change == .value("low"))
        #expect(!correction.learns)
    }

    @Test("Anthropic: temperature and top_p together lose top_p")
    func bothSampling() throws {
        let sent = try body(#"{"model":"m","max_tokens":8,"temperature":0.5,"top_p":0.9,"messages":[]}"#)
        let said = "`temperature` and `top_p` cannot both be specified for this model. Please use only one."
        let correction = GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .anthropicMessages)
        #expect(correction?.parameter == "top_p")
        #expect(correction?.change == .remove)
    }

    @Test("vLLM and Mistral: an extra input that is not permitted is left out", arguments: [
        "1 validation error for ChatCompletionRequest\nstream_options\n  Extra inputs are not permitted",
        #"[{"type":"extra_forbidden","loc":["body","stream_options"],"msg":"Extra inputs are not permitted"}]"#,
    ])
    func extraInputs(said: String) throws {
        let sent = try body(#"{"model":"m","messages":[],"stream":true,"stream_options":{"include_usage":true}}"#)
        let correction = GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .openAIChat)
        #expect(correction?.parameter == "stream_options")
        #expect(correction?.change == .remove)
    }

    @Test("LiteLLM: a parameter the backend does not support is left out")
    func liteLLM() throws {
        let sent = try body(#"{"model":"m","messages":[],"reasoning_effort":"high"}"#)
        let said = "litellm.UnsupportedParamsError: openai does not support parameters: ['reasoning_effort'], for model=x. To drop these, set `litellm.drop_params=True`"
        let correction = GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .openAIChat)
        #expect(correction?.parameter == "reasoning_effort")
        #expect(correction?.change == .remove)
    }

    @Test("parallel_tool_calls without tools is left out of this request, and not remembered")
    func conditional() throws {
        let sent = try body(#"{"model":"m","messages":[],"parallel_tool_calls":true}"#)
        let said = "Invalid value for 'parallel_tool_calls': 'parallel_tool_calls' is only allowed when 'tools' are specified."
        let correction = try #require(GatewayParameterRefusal.correction(status: 400, message: said, body: sent, wire: .openAIChat))
        #expect(correction.change == .remove)
        #expect(!correction.learns)
    }

    @Test("nothing is corrected when the refusal is about the conversation, a tool, a key, or not a 400", arguments: [
        (400, "messages.1.content: tool_use ids must be unique"),
        (400, "Invalid schema for function 'read_file': 'additionalProperties' is required"),
        (400, "The user message is too long for this model."),
        (401, "Unsupported parameter: 'temperature'"),
        (429, "Rate limit reached for max_tokens per minute"),
    ])
    func leavesTheRestAlone(status: Int, said: String) throws {
        let sent = try body(#"{"model":"m","messages":[{"role":"user","content":"x"}],"tools":[],"temperature":1,"user":"u"}"#)
        #expect(GatewayParameterRefusal.correction(status: status, message: said, body: sent, wire: .openAIChat) == nil)
    }

    @Test("the Anthropic token limit is never removed, because the protocol requires it")
    func anthropicLimitStays() throws {
        let sent = try body(#"{"model":"m","max_tokens":8,"messages":[]}"#)
        #expect(GatewayParameterRefusal.correction(
            status: 400, message: "max_tokens: unsupported", body: sent, wire: .anthropicMessages
        ) == nil)
    }
}

@Suite("Applying a profile to a request before it is sent", .tags(.agentProtocol))
struct GatewayAdaptationTests {
    private let date = Date(timeIntervalSince1970: 0)

    private func profile(_ change: (inout GatewayModelProfile) -> Void) -> GatewayModelProfile {
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "luna"))
        change(&profile)
        return profile
    }

    @Test("no profile, no change and no note")
    func nothing() throws {
        let body = try #require(GatewayJSON.parse(#"{"model":"m","max_tokens":5}"#))
        let adapted = GatewayAdaptation.apply(nil, to: body, wire: .openAIChat)
        #expect(adapted.body == body)
        #expect(adapted.notes.isEmpty)
    }

    @Test("a learned token-limit name, a refused parameter and the minimum budget are applied up front, each named")
    func upFront() throws {
        let luna = profile { profile in
            profile.set(\.tokenLimitParameter, .maxTokens, from: .learned, at: date)
            profile.refuse("temperature", from: .learned, at: date)
            profile.set(\.minimumOutputBudget, 1_024, from: .probed, at: date)
        }
        let body = try #require(GatewayJSON.parse(
            #"{"model":"luna","messages":[{"role":"user","content":"temperature"}],"max_completion_tokens":16,"temperature":0.2,"tools":[]}"#
        ))
        let adapted = GatewayAdaptation.apply(luna, to: body, wire: .openAIChat)
        #expect(adapted.body.text == #"{"model":"luna","messages":[{"role":"user","content":"temperature"}],"max_tokens":1024,"tools":[]}"#)
        #expect(adapted.notes.count == 3)
        #expect(adapted.notes[0].contains("max_tokens in place of max_completion_tokens"))
        #expect(adapted.notes[1].contains("from 16 to 1024"))
        #expect(adapted.notes[2].contains("Left out temperature"))
    }

    @Test("a learned output ceiling lowers a limit above it, and a declared one does not")
    func ceiling() throws {
        let body = try #require(GatewayJSON.parse(#"{"model":"m","max_tokens":200000,"messages":[]}"#))
        let learned = GatewayAdaptation.apply(profile { $0.set(\.maxOutputTokens, 131_072, from: .learned, at: date) }, to: body, wire: .anthropicMessages)
        #expect(learned.body["max_tokens"]?.int == 131_072)
        let declared = GatewayAdaptation.apply(profile { $0.set(\.maxOutputTokens, 131_072, from: .declared, at: date) }, to: body, wire: .anthropicMessages)
        #expect(declared.body["max_tokens"]?.int == 200_000)
        #expect(declared.notes.isEmpty)
    }

    @Test("an empty answer is one with no text and no tool call that ran out of output or spent it reasoning")
    func emptyAnswer() {
        let empty = GatewayCanonicalResponse(id: "a", model: "m", parts: [.text("  ")], stop: .maxTokens, usage: GatewayUsage(output: 16, reasoning: 16))
        #expect(GatewayEmptyAnswer.isEmpty(empty))
        let said = GatewayCanonicalResponse(id: "a", model: "m", parts: [.text("ok")], stop: .maxTokens, usage: GatewayUsage(output: 16))
        #expect(!GatewayEmptyAnswer.isEmpty(said))
        let called = GatewayCanonicalResponse(
            id: "a", model: "m", parts: [.toolCall(id: "c", name: "t", arguments: "{}")], stop: .maxTokens, usage: GatewayUsage()
        )
        #expect(!GatewayEmptyAnswer.isEmpty(called))
        let finished = GatewayCanonicalResponse(id: "a", model: "m", parts: [], stop: .endTurn, usage: GatewayUsage(output: 1))
        #expect(!GatewayEmptyAnswer.isEmpty(finished))
        let silent = GatewayCanonicalResponse(id: "a", model: "m", parts: [], stop: .endTurn, usage: GatewayUsage(output: 16))
        #expect(GatewayEmptyAnswer.isEmpty(silent, limit: 16))
        #expect(!GatewayEmptyAnswer.isEmpty(silent, limit: 4_000))
        #expect(GatewayEmptyAnswer.retryLimit(after: 16, profile: nil) == 1_024)
        #expect(GatewayEmptyAnswer.retryLimit(after: 4_000, profile: nil) == 32_000)
        let capped = profile { $0.set(\.maxOutputTokens, 4_000, from: .declared, at: date) }
        #expect(GatewayEmptyAnswer.retryLimit(after: 4_000, profile: capped) == nil)
    }
}
