import Foundation
import Testing
@testable import Core

@Suite("Gateway exchange", .tags(.agentProtocol))
struct GatewayExchangeTests {
    private let wire = GatewayWireProtocol.anthropicMessages

    private func assemble(
        _ events: [GatewayStreamEvent],
        customTools: Set<String> = []
    ) -> (response: GatewayCanonicalResponse, failure: GatewayUpstreamError?) {
        var assembler = GatewayResponseAssembler(origin: wire, customTools: customTools)
        for event in events { assembler.add(event) }
        let response = assembler.response()
        return (response, assembler.failure)
    }

    @Test("text deltas join into one text part with the id, model and stop reason")
    func assemblesText() {
        let result = assemble([
            .start(id: "msg_1", model: "m"),
            .textDelta("Hel"),
            .textDelta("lo"),
            .usage(GatewayUsage(freshInput: 4, output: 2)),
            .finish(.maxTokens),
        ])
        #expect(result.response.id == "msg_1")
        #expect(result.response.model == "m")
        #expect(result.response.parts == [.text("Hello")])
        #expect(result.response.stop == .maxTokens)
        #expect(result.response.usage == GatewayUsage(freshInput: 4, output: 2))
        #expect(result.failure == nil)
    }

    @Test("a stream with no finish ends the turn")
    func defaultStop() {
        #expect(assemble([.start(id: "a", model: "m"), .textDelta("x")]).response.stop == .endTurn)
        #expect(assemble([]).response.parts.isEmpty)
    }

    @Test("thinking with a signature comes before the text it precedes, and signature pieces concatenate")
    func assemblesThinking() {
        let result = assemble([
            .thinkingDelta("hm"),
            .thinkingDelta("m"),
            .thinkingSignature("ab"),
            .thinkingSignature("cd"),
            .textDelta("answer"),
        ])
        #expect(result.response.parts == [
            .thinking(text: "hmm", signature: "abcd", origin: wire),
            .text("answer"),
        ])
    }

    @Test("thinking after text starts a new part, and a signature alone is kept")
    func thinkingAfterText() {
        let result = assemble([
            .textDelta("first"),
            .thinkingDelta("t"),
            .thinkingSignature("s"),
            .textDelta("second"),
            .thinkingSignature("only"),
        ])
        #expect(result.response.parts == [
            .text("first"),
            .thinking(text: "t", signature: "s", origin: wire),
            .text("second"),
            .thinking(text: "", signature: "only", origin: wire),
        ])
    }

    @Test("redacted thinking is kept in order between the text around it")
    func assemblesRedacted() {
        let result = assemble([
            .textDelta("a"),
            .redactedThinking("blob"),
            .thinkingDelta("t"),
            .textDelta("b"),
        ])
        #expect(result.response.parts == [
            .text("a"),
            .redactedThinking(data: "blob", origin: wire),
            .thinking(text: "t", signature: nil, origin: wire),
            .text("b"),
        ])
    }

    @Test("interleaved parallel tool calls assemble in index order with their own arguments")
    func assemblesParallelTools() {
        let result = assemble([
            .toolCallStart(index: 0, id: "c0", name: "read"),
            .toolCallStart(index: 1, id: "c1", name: "write"),
            .toolCallDelta(index: 0, arguments: "{\"path\":"),
            .toolCallDelta(index: 1, arguments: "{\"data\":\"x\"}"),
            .toolCallDelta(index: 0, arguments: "\"a.txt\"}"),
            .finish(.toolUse),
        ])
        #expect(result.response.parts == [
            .toolCall(id: "c0", name: "read", arguments: "{\"path\":\"a.txt\"}"),
            .toolCall(id: "c1", name: "write", arguments: "{\"data\":\"x\"}"),
        ])
        #expect(result.response.stop == .toolUse)
    }

    @Test("text and thinking before tool calls come first and tool calls follow in the order they appeared")
    func toolCallsFollowText() {
        let result = assemble([
            .toolCallStart(index: 3, id: "late", name: "b"),
            .textDelta("t"),
            .toolCallStart(index: 1, id: "early", name: "a"),
        ])
        #expect(result.response.parts == [
            .text("t"),
            .toolCall(id: "late", name: "b", arguments: "{}"),
            .toolCall(id: "early", name: "a", arguments: "{}"),
        ])
    }

    @Test("a repeated start keeps the arguments already received and a delta before any start still makes a call")
    func repeatedStartAndOrphanDelta() {
        let result = assemble([
            .toolCallStart(index: 0, id: "c", name: "n"),
            .toolCallDelta(index: 0, arguments: "{\"a\":1}"),
            .toolCallStart(index: 0, id: "c", name: "n"),
            .toolCallDelta(index: 5, arguments: "{}"),
        ])
        #expect(result.response.parts == [
            .toolCall(id: "c", name: "n", arguments: "{\"a\":1}"),
            .toolCall(id: "", name: "", arguments: "{}"),
        ])
    }

    @Test("custom tools are marked custom and the rest stay functions")
    func marksCustomTools() {
        let result = assemble([
            .toolCallStart(index: 0, id: "c0", name: "apply_patch"),
            .toolCallDelta(index: 0, arguments: GatewayTool.customArguments("*** Begin Patch")),
            .toolCallStart(index: 1, id: "c1", name: "shell"),
        ], customTools: ["apply_patch"])
        guard case .toolCall(_, _, _, let first, _) = result.response.parts[0],
              case .toolCall(_, _, _, let second, _) = result.response.parts[1]
        else {
            Issue.record("expected two tool calls")
            return
        }
        #expect(first == .custom)
        #expect(second == .function)
    }

    @Test("empty arguments become an empty object")
    func defaultsEmptyArguments() {
        let result = assemble([
            .toolCallStart(index: 0, id: "c", name: "n"),
            .toolCallDelta(index: 0, arguments: ""),
        ])
        #expect(result.response.parts == [.toolCall(id: "c", name: "n", arguments: "{}")])
    }

    @Test("a later usage event with zero input keeps the earlier input and takes the larger output")
    func mergesUsage() {
        var assembler = GatewayResponseAssembler(origin: wire)
        assembler.add(.usage(GatewayUsage(freshInput: 10, cacheRead: 5, cacheWrite: 2, output: 1)))
        assembler.add(.usage(GatewayUsage(output: 20, reasoning: 7)))
        #expect(assembler.currentUsage == GatewayUsage(freshInput: 10, cacheRead: 5, cacheWrite: 2, output: 20, reasoning: 7))
        assembler.add(.usage(GatewayUsage(output: 3)))
        #expect(assembler.currentUsage.output == 20)
        assembler.add(.usage(GatewayUsage(freshInput: 99, output: 25)))
        #expect(assembler.currentUsage == GatewayUsage(freshInput: 99, cacheRead: 0, cacheWrite: 0, output: 25, reasoning: 7))
    }

    @Test("a failure is recorded and does not discard what came before")
    func recordsFailure() {
        let result = assemble([
            .textDelta("partial"),
            .failure(status: 529, kind: "overloaded_error", message: "Overloaded"),
        ])
        #expect(result.failure == GatewayUpstreamError(status: 529, kind: "overloaded_error", message: "Overloaded"))
        #expect(result.response.parts == [.text("partial")])
    }

    @Test("events for a response, fed to a fresh assembler, reproduce the response")
    func eventsRoundTrip() {
        let response = GatewayCanonicalResponse(
            id: "msg_9",
            model: "claude",
            parts: [
                .redactedThinking(data: "blob", origin: wire),
                .thinking(text: "think", signature: "sig", origin: wire),
                .text("answer"),
                .toolCall(id: "c0", name: "read", arguments: "{\"path\":\"a\"}"),
                .toolCall(id: "c1", name: "write", arguments: "{\"x\":[1,2]}"),
            ],
            stop: .toolUse,
            usage: GatewayUsage(freshInput: 12, cacheRead: 3, cacheWrite: 1, output: 40, reasoning: 8)
        )
        let events = GatewayResponseAssembler.events(for: response)
        #expect(events.first == .start(id: "msg_9", model: "claude"))
        #expect(events.last == .finish(.toolUse))
        #expect(assemble(events).response == response)
    }

    @Test("events for a response skip parts that cannot be streamed and number tool calls from zero")
    func eventsSkipUnstreamable() {
        let response = GatewayCanonicalResponse(
            id: "i",
            model: "m",
            parts: [
                .image(.url("u")),
                .toolCall(id: "a", name: "n", arguments: "{}"),
                .opaque(origin: wire, .null),
                .toolCall(id: "b", name: "n", arguments: "{}"),
            ],
            stop: .endTurn,
            usage: GatewayUsage()
        )
        let indexes = GatewayResponseAssembler.events(for: response).compactMap { event -> Int? in
            if case .toolCallStart(let index, _, _) = event { return index }
            return nil
        }
        #expect(indexes == [0, 1])
    }

    @Test("usage derives input tokens, hit rate and the spend token usage")
    func usageDerived() {
        let usage = GatewayUsage(freshInput: 10, cacheRead: 30, cacheWrite: 5, output: 7, reasoning: 2)
        #expect(usage.inputTokens == 45)
        #expect(usage.cachedInputTokens == 30)
        #expect(usage.outputTokens == 7)
        #expect(usage.cacheHitRate == 30.0 / 45.0)
        #expect(!usage.isEmpty)
        let tokens = usage.tokenUsage
        #expect(tokens.freshInput == 10)
        #expect(tokens.cacheRead == 30)
        #expect(tokens.cacheWriteShort == 5)
        #expect(tokens.output == 7)
    }

    @Test("usage with no input has no hit rate and is empty when nothing was produced either")
    func usageEmpty() {
        #expect(GatewayUsage().cacheHitRate == nil)
        #expect(GatewayUsage().isEmpty)
        #expect(GatewayUsage(output: 5).cacheHitRate == nil)
        #expect(!GatewayUsage(output: 5).isEmpty)
    }

    @Test("budget for an effort follows the table and is case insensitive")
    func effortBudgets() {
        #expect(GatewayReasoning.budget(forEffort: "none") == 0)
        #expect(GatewayReasoning.budget(forEffort: "off") == 0)
        #expect(GatewayReasoning.budget(forEffort: "minimal") == 1_024)
        #expect(GatewayReasoning.budget(forEffort: "low") == 4_096)
        #expect(GatewayReasoning.budget(forEffort: "medium") == 10_000)
        #expect(GatewayReasoning.budget(forEffort: "HIGH") == 24_000)
        #expect(GatewayReasoning.budget(forEffort: "xhigh") == 32_000)
        #expect(GatewayReasoning.budget(forEffort: "max") == 32_000)
        #expect(GatewayReasoning.budget(forEffort: "unheard of") == 32_000)
    }

    @Test("effort for a budget follows the table at its edges")
    func budgetEfforts() {
        #expect(GatewayReasoning.effort(forBudget: 0) == "minimal")
        #expect(GatewayReasoning.effort(forBudget: 2_047) == "minimal")
        #expect(GatewayReasoning.effort(forBudget: 2_048) == "low")
        #expect(GatewayReasoning.effort(forBudget: 8_191) == "low")
        #expect(GatewayReasoning.effort(forBudget: 8_192) == "medium")
        #expect(GatewayReasoning.effort(forBudget: 16_383) == "medium")
        #expect(GatewayReasoning.effort(forBudget: 16_384) == "high")
        #expect(GatewayReasoning.effort(forBudget: 1_000_000) == "high")
        for effort in ["minimal", "low", "medium", "high"] {
            #expect(GatewayReasoning.effort(forBudget: GatewayReasoning.budget(forEffort: effort)) == effort)
        }
        #expect(GatewayReasoning.efforts.contains("xhigh"))
    }

    @Test("a signature on its own protocol passes through untouched")
    func wrapSameProtocol() {
        #expect(GatewaySignature.wrap("abc", origin: .anthropicMessages, for: .anthropicMessages) == "abc")
        #expect(GatewaySignature.wrap(nil, origin: .gemini, for: .gemini) == "")
        let unwrapped = GatewaySignature.unwrap("abc", receivedOn: .anthropicMessages)
        #expect(unwrapped.signature == "abc")
        #expect(unwrapped.origin == .anthropicMessages)
    }

    @Test("a foreign signature is tagged with its origin and comes back with it")
    func wrapForeign() {
        let wrapped = GatewaySignature.wrap("abc", origin: .openAIResponses, for: .anthropicMessages)
        #expect(wrapped != "abc")
        #expect(wrapped.hasSuffix("abc"))
        let back = GatewaySignature.unwrap(wrapped, receivedOn: .anthropicMessages)
        #expect(back.signature == "abc")
        #expect(back.origin == .openAIResponses)
        let colons = GatewaySignature.unwrap(GatewaySignature.wrap("a:b:c", origin: .gemini, for: .openAIChat), receivedOn: .openAIChat)
        #expect(colons.signature == "a:b:c")
        #expect(colons.origin == .gemini)
    }

    @Test("an empty foreign signature round trips as nil with the origin kept")
    func wrapEmptyForeign() {
        for empty in [nil, ""] as [String?] {
            let wrapped = GatewaySignature.wrap(empty, origin: .openAIResponses, for: .anthropicMessages)
            let back = GatewaySignature.unwrap(wrapped, receivedOn: .anthropicMessages)
            #expect(back.signature == nil)
            #expect(back.origin == .openAIResponses)
        }
    }

    @Test("an untagged or malformed tag is the receiving protocol's own signature")
    func unwrapUntagged() {
        for raw in ["plain", "", "udgw:bogus:abc", "udgw:nocolon", "udgw:", "xudgw:openai_chat:abc"] {
            let result = GatewaySignature.unwrap(raw, receivedOn: .gemini)
            #expect(result.signature == raw)
            #expect(result.origin == .gemini)
        }
        let none = GatewaySignature.unwrap(nil, receivedOn: .gemini)
        #expect(none.signature == nil)
        #expect(none.origin == .gemini)
    }

    @Test("stripping cache control removes every marker, including in tool results and on tools, and leaves thinking alone")
    func stripsCacheControl() {
        let cache = GatewayJSON.fields(["type": .string("ephemeral")])
        let opaque = GatewayPart.opaque(origin: .gemini, .fields(["cache_control": cache]))
        let thinking = GatewayPart.thinking(text: "t", signature: "s", origin: .anthropicMessages)
        let redacted = GatewayPart.redactedThinking(data: "d", origin: .anthropicMessages)
        let schema = GatewayJSON.fields(["type": .string("object")])
        let marked = GatewayCanonicalRequest(
            model: "m",
            system: [.text("sys", cache: cache), .text("plain")],
            messages: [
                GatewayMessage(role: .user, parts: [
                    .text("hi", cache: cache),
                    .image(.url("u"), cache: cache),
                    .toolResult(id: "r", content: [.text("out", cache: cache), .image(.url("v"), cache: cache)], isError: true, kind: .custom, cache: cache),
                ]),
                GatewayMessage(role: .assistant, parts: [
                    thinking,
                    redacted,
                    opaque,
                    .toolCall(id: "c", name: "n", arguments: "{}", kind: .custom, cache: cache),
                ]),
            ],
            tools: [
                GatewayTool(name: "t", description: "d", schema: schema, kind: .custom, strict: true, cache: cache),
                GatewayTool(name: "u", schema: schema),
            ],
            maxOutputTokens: 100,
            stream: true
        )
        let expected = GatewayCanonicalRequest(
            model: "m",
            system: [.text("sys"), .text("plain")],
            messages: [
                GatewayMessage(role: .user, parts: [
                    .text("hi"),
                    .image(.url("u")),
                    .toolResult(id: "r", content: [.text("out"), .image(.url("v"))], isError: true, kind: .custom),
                ]),
                GatewayMessage(role: .assistant, parts: [
                    thinking,
                    redacted,
                    opaque,
                    .toolCall(id: "c", name: "n", arguments: "{}", kind: .custom),
                ]),
            ],
            tools: [
                GatewayTool(name: "t", description: "d", schema: schema, kind: .custom, strict: true),
                GatewayTool(name: "u", schema: schema),
            ],
            maxOutputTokens: 100,
            stream: true
        )
        #expect(marked.strippingCacheControl() == expected)
        #expect(expected.strippingCacheControl() == expected)
    }

    @Test("custom tool arguments and input round trip a multi line string with quotes")
    func customToolRoundTrip() throws {
        let input = "*** Begin Patch\n*** Update File: a.txt\n-say \"hi\"\n+say \"bye\"\t\\ done\n*** End Patch\n"
        let arguments = GatewayTool.customArguments(input)
        #expect(arguments.hasPrefix("{\"input\":"))
        #expect(GatewayJSON.parse(arguments)?["input"]?.string == input)
        #expect(GatewayTool.customInput(from: arguments) == input)
        #expect(GatewayTool.customInput(from: "not json") == "not json")
        #expect(GatewayTool.customInput(from: "{\"other\":1}") == "{\"other\":1}")
        #expect(GatewayTool.customInputSchema["required"]?[0]?.string == "input")
    }

    @Test("a random identifier has the prefix and length asked for")
    func randomIdentifiers() {
        let first = GatewayIdentifiers.random("call_")
        #expect(first.hasPrefix("call_"))
        #expect(first.count == 5 + 24)
        #expect(GatewayIdentifiers.random("x", length: 8).count == 9)
        #expect(first != GatewayIdentifiers.random("call_"))
    }
}
