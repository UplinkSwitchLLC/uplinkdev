import Testing
import Foundation
@testable import Core

private func json(_ text: String) throws -> GatewayJSON {
    try #require(GatewayJSON.parse(text))
}

private func roundTrip(_ text: String, definition: GatewayModelDefinition? = nil) throws -> (GatewayJSON, GatewayEncodedRequest) {
    let body = try json(text)
    let request = try AnthropicMessagesCodec.decodeRequest(body)
    return (body, AnthropicMessagesCodec.encodeRequest(request, definition: definition))
}

private func sse(_ data: String) throws -> ServerSentEvent {
    let parsed = try json(data)
    return ServerSentEvent(event: parsed["type"]?.string, data: data)
}

private func assemble(_ events: [ServerSentEvent]) -> GatewayCanonicalResponse {
    var decoder = AnthropicMessagesCodec.makeStreamDecoder()
    var assembler = GatewayResponseAssembler(origin: .anthropicMessages)
    for event in events {
        for canonical in decoder.decode(event) { assembler.add(canonical) }
    }
    for canonical in decoder.finish() { assembler.add(canonical) }
    return assembler.response()
}

private func encode(_ events: [GatewayStreamEvent], origin: GatewayWireProtocol = .anthropicMessages) -> [ServerSentEvent] {
    var encoder = AnthropicMessagesCodec.makeStreamEncoder(request: GatewayCanonicalRequest(model: "claude-opus-5"), origin: origin)
    var out: [ServerSentEvent] = []
    for event in events { out += encoder.encode(event) }
    out += encoder.finish()
    return out
}

private func payloads(_ events: [ServerSentEvent]) -> [GatewayJSON] {
    events.compactMap { GatewayJSON.parse($0.data) }
}

@Suite("Anthropic Messages request codec", .tags(.agentProtocol))
struct GatewayAnthropicRequestCodecTests {
    static let full = #"""
    {"model":"claude-opus-4-5","max_tokens":4096,\#
    "system":[{"type":"text","text":"You are terse.","cache_control":{"type":"ephemeral"}},{"type":"text","text":"Second."}],\#
    "messages":[\#
    {"role":"user","content":[{"type":"text","text":"Read the file.","cache_control":{"type":"ephemeral","ttl":"1h"}},\#
    {"type":"image","source":{"type":"base64","media_type":"image/png","data":"iVBOR"}},\#
    {"type":"document","source":{"type":"text","media_type":"text/plain","data":"hi"}}]},\#
    {"role":"assistant","content":[{"type":"thinking","thinking":"Need to read.","signature":"sig-abc"},\#
    {"type":"redacted_thinking","data":"enc-xyz"},{"type":"text","text":"Reading."},\#
    {"type":"tool_use","id":"toolu_1","name":"read_file","input":{"path":"a.txt","limit":10},"cache_control":{"type":"ephemeral"}}]},\#
    {"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":[{"type":"text","text":"line one"},\#
    {"type":"image","source":{"type":"url","url":"https://example.com/a.png"}}],"is_error":true,"cache_control":{"type":"ephemeral"}},\#
    {"type":"text","text":"Go on."}]},\#
    {"role":"assistant","content":"Done."}],\#
    "tools":[{"name":"read_file","description":"Reads a file.","input_schema":{"type":"object","required":["path"],\#
    "properties":{"path":{"type":"string"},"limit":{"type":"integer"}}},"cache_control":{"type":"ephemeral"}}],\#
    "tool_choice":{"type":"auto","disable_parallel_tool_use":true},\#
    "thinking":{"type":"enabled","budget_tokens":2048},\#
    "stop_sequences":["END"],"stream":true}
    """#

    @Test("adaptive thinking with an effort survives decode and encode for a model that takes it")
    func adaptiveRoundTrip() throws {
        let adaptive = #"""
        {"model":"claude-opus-5","max_tokens":4096,"messages":[{"role":"user","content":"hi"}],\#
        "thinking":{"type":"adaptive"},"output_config":{"effort":"xhigh"},"stream":true}
        """#
        let (body, encoded) = try roundTrip(adaptive)
        #expect(encoded.body == body)
        #expect(encoded.notes.isEmpty)
    }

    @Test("a full request survives decode and encode byte for byte, cache_control and schema key order included")
    func fullRoundTrip() throws {
        let (body, encoded) = try roundTrip(Self.full)
        #expect(encoded.body == body)
        #expect(encoded.body.text == body.text)
        #expect(encoded.notes.isEmpty)
    }

    @Test("decoding a full request yields the canonical parts in order")
    func fullDecode() throws {
        let request = try AnthropicMessagesCodec.decodeRequest(try json(Self.full))
        let ephemeral = GatewayJSON.fields(["type": .string("ephemeral")])
        #expect(request.system == [.text("You are terse.", cache: ephemeral), .text("Second.")])
        #expect(request.messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(request.messages[1].parts == [
            .thinking(text: "Need to read.", signature: "sig-abc", origin: .anthropicMessages),
            .redactedThinking(data: "enc-xyz", origin: .anthropicMessages),
            .text("Reading."),
            .toolCall(id: "toolu_1", name: "read_file", arguments: #"{"path":"a.txt","limit":10}"#, cache: ephemeral),
        ])
        #expect(request.messages[2].parts == [
            .toolResult(
                id: "toolu_1",
                content: [.text("line one"), .image(.url("https://example.com/a.png"))],
                isError: true,
                cache: ephemeral
            ),
            .text("Go on."),
        ])
        guard case .opaque(let origin, let block) = request.messages[0].parts[2] else {
            Issue.record("the document block is not opaque")
            return
        }
        #expect(origin == .anthropicMessages)
        #expect(block["type"]?.string == "document")
        #expect(request.tools.first?.schema.members?.map(\.key) == ["type", "required", "properties"])
        #expect(request.tools.first?.schema["properties"]?.members?.map(\.key) == ["path", "limit"])
        #expect(request.reasoning == GatewayReasoning(budgetTokens: 2048))
        #expect(request.toolChoice == .automatic)
        #expect(request.parallelToolCalls == false)
        #expect(request.stop == ["END"])
        #expect(request.stream)
        #expect(request.notes.isEmpty)
    }

    @Test("string forms of system and content decode to one text part and encode back as strings")
    func stringForms() throws {
        let text = #"{"model":"m","max_tokens":100,"system":"Be brief.","messages":[{"role":"user","content":"Hi"}]}"#
        let (body, encoded) = try roundTrip(text)
        let request = try AnthropicMessagesCodec.decodeRequest(body)
        #expect(request.system == [.text("Be brief.")])
        #expect(request.messages == [GatewayMessage(role: .user, parts: [.text("Hi")])])
        #expect(encoded.body == body)
    }

    @Test("an array system of plain text blocks stays an array, and a single cached block stays a block")
    func arraySystem() throws {
        for text in [
            #"{"model":"m","max_tokens":100,"system":[{"type":"text","text":"a"},{"type":"text","text":"b"}],"messages":[]}"#,
            #"{"model":"m","max_tokens":100,"system":[{"type":"text","text":"a","cache_control":{"type":"ephemeral"}}],"messages":[]}"#,
        ] {
            let (body, encoded) = try roundTrip(text)
            #expect(encoded.body == body)
        }
    }

    @Test("a tool result with string content and no error flag round trips")
    func stringToolResult() throws {
        let text = #"""
        {"model":"m","max_tokens":100,"messages":[{"role":"user","content":[\#
        {"type":"tool_result","tool_use_id":"t1","content":"ok"}]}]}
        """#
        let (body, encoded) = try roundTrip(text)
        #expect(encoded.body == body)
        let request = try AnthropicMessagesCodec.decodeRequest(body)
        #expect(request.messages[0].parts == [.toolResult(id: "t1", content: [.text("ok")])])
    }

    @Test("a wrapped signature from another protocol decodes with that origin")
    func wrappedSignatureDecodes() throws {
        let text = #"""
        {"model":"m","max_tokens":100,"messages":[{"role":"assistant","content":[\#
        {"type":"thinking","thinking":"t","signature":"udgw:openai_responses:abc"},\#
        {"type":"redacted_thinking","data":"udgw:gemini:zzz"}]}]}
        """#
        let request = try AnthropicMessagesCodec.decodeRequest(try json(text))
        #expect(request.messages[0].parts == [
            .thinking(text: "t", signature: "abc", origin: .openAIResponses),
            .redactedThinking(data: "zzz", origin: .gemini),
        ])
    }

    @Test("thinking from another origin is left out of the upstream request with a note")
    func foreignThinkingLeftOut() {
        let request = GatewayCanonicalRequest(model: "m", messages: [
            GatewayMessage(role: .user, parts: [.text("q")]),
            GatewayMessage(role: .assistant, parts: [
                .thinking(text: "plan", signature: "enc", origin: .openAIResponses),
                .redactedThinking(data: "x", origin: .gemini),
                .thinking(text: "unsigned", signature: nil, origin: .anthropicMessages),
                .opaque(origin: .openAIResponses, .fields(["type": .string("web_search_call")])),
                .text("answer"),
            ]),
        ], maxOutputTokens: 100)
        let encoded = AnthropicMessagesCodec.encodeRequest(request, definition: nil)
        #expect(encoded.body["messages"]?[1]?["content"] == .string("answer"))
        #expect(encoded.notes.contains { $0.contains("thinking from OpenAI Responses") })
        #expect(encoded.notes.contains { $0.contains("redacted thinking from Gemini") })
        #expect(encoded.notes.contains { $0.contains("no signature") })
        #expect(encoded.notes.contains { $0.contains("OpenAI Responses item") })
    }

    @Test("consecutive messages of the same role merge into one, and a late system message joins as user text")
    func mergesRoles() {
        let request = GatewayCanonicalRequest(model: "m", system: [.text("sys")], messages: [
            GatewayMessage(role: .user, parts: [.text("a")]),
            GatewayMessage(role: .system, parts: [.text("late rule")]),
            GatewayMessage(role: .user, parts: [.text("b")]),
            GatewayMessage(role: .assistant, parts: [.text("c")]),
            GatewayMessage(role: .assistant, parts: [.toolCall(id: "t1", name: "f", arguments: "")]),
        ], maxOutputTokens: 100)
        let encoded = AnthropicMessagesCodec.encodeRequest(request, definition: nil)
        let messages = encoded.body["messages"]?.items ?? []
        #expect(messages.count == 2)
        #expect(messages[0]["role"]?.string == "user")
        #expect(messages[0]["content"]?.items?.compactMap { $0["text"]?.string } == ["a", "late rule", "b"])
        #expect(messages[1]["content"]?.items?.map { $0["type"]?.string } == ["text", "tool_use"])
        #expect(messages[1]["content"]?[1]?["input"] == .object([]))
        #expect(encoded.body["system"] == .string("sys"))
        #expect(encoded.notes == ["Sent a system message from later in the conversation as a user message."])
    }

    @Test("tool call arguments that are not a JSON object are sent as {} with a note")
    func badArguments() {
        let request = GatewayCanonicalRequest(model: "m", messages: [
            GatewayMessage(role: .assistant, parts: [.toolCall(id: "t1", name: "f", arguments: "{not json")]),
        ], maxOutputTokens: 10)
        let encoded = AnthropicMessagesCodec.encodeRequest(request, definition: nil)
        #expect(encoded.body["messages"]?[0]?["content"]?[0]?["input"] == .object([]))
        #expect(encoded.notes.contains { $0.contains("f tool call") })
    }

    @Test("a custom tool is sent as an ordinary tool with its schema", arguments: [true, false])
    func customTool(strict: Bool) {
        let tool = GatewayTool(name: "apply_patch", schema: GatewayTool.customInputSchema, kind: .custom, strict: strict)
        let request = GatewayCanonicalRequest(model: "m", tools: [tool], maxOutputTokens: 10)
        let encoded = AnthropicMessagesCodec.encodeRequest(request, definition: nil)
        #expect(encoded.body["tools"] == .array([.fields([
            "name": .string("apply_patch"),
            "input_schema": GatewayTool.customInputSchema,
        ])]))
        #expect(encoded.notes.contains { $0.contains("strict") } == strict)
    }

    @Test("a provider-hosted tool is left out and named in the notes")
    func hostedTool() throws {
        let text = #"""
        {"model":"m","max_tokens":10,"messages":[],"metadata":{"user_id":"u"},"top_k":5,"tools":[\#
        {"type":"web_search_20250305","name":"web_search","max_uses":5},\#
        {"type":"custom","name":"lookup","input_schema":{"type":"object"}}]}
        """#
        let request = try AnthropicMessagesCodec.decodeRequest(try json(text))
        #expect(request.tools.map(\.name) == ["lookup"])
        #expect(request.notes == [
            "Left out the provider-hosted tool web_search (web_search_20250305).",
            "Left out the request field top_k.",
        ])
    }

    @Test("tool_choice decodes to the canonical choice", arguments: [
        (#"{"type":"auto"}"#, GatewayToolChoice.automatic, Bool?.none),
        (#"{"type":"any","disable_parallel_tool_use":true}"#, GatewayToolChoice.required, Bool?.some(false)),
        (#"{"type":"tool","name":"f"}"#, GatewayToolChoice.tool("f"), Bool?.none),
        (#"{"type":"none"}"#, GatewayToolChoice.none, Bool?.none),
    ])
    func toolChoiceDecodes(wire: String, choice: GatewayToolChoice, parallel: Bool?) throws {
        let text = #"{"model":"m","max_tokens":1,"messages":[],"tool_choice":"# + wire + "}"
        let request = try AnthropicMessagesCodec.decodeRequest(try json(text))
        #expect(request.toolChoice == choice)
        #expect(request.parallelToolCalls == parallel)
    }

    @Test("tool_choice encodes from the canonical choice", arguments: [
        (GatewayToolChoice?.some(.automatic), Bool?.none, #"{"type":"auto"}"#),
        (GatewayToolChoice?.some(.required), Bool?.none, #"{"type":"any"}"#),
        (GatewayToolChoice?.some(.tool("f")), Bool?.some(false), #"{"type":"tool","name":"f","disable_parallel_tool_use":true}"#),
        (GatewayToolChoice?.some(GatewayToolChoice.none), Bool?.some(false), #"{"type":"none"}"#),
        (GatewayToolChoice?.none, Bool?.some(false), #"{"type":"auto","disable_parallel_tool_use":true}"#),
        (GatewayToolChoice?.none, Bool?.some(true), "null"),
    ])
    func toolChoiceEncodes(choice: GatewayToolChoice?, parallel: Bool?, wire: String) throws {
        let request = GatewayCanonicalRequest(
            model: "m",
            tools: [GatewayTool(name: "f", schema: .fields(["type": .string("object")]))],
            toolChoice: choice,
            parallelToolCalls: parallel,
            maxOutputTokens: 1
        )
        let encoded = AnthropicMessagesCodec.encodeRequest(request, definition: nil)
        #expect((encoded.body["tool_choice"] ?? .null) == (try json(wire)))
    }

    @Test("the caller's max_tokens is never raised for thinking: the budget fits under it or is left out", arguments: [
        (Int?.none, Int?.none, GatewayReasoning?.none, 8_192, Int?.none, true),
        (Int?.none, Int?.some(64_000), GatewayReasoning?.none, 64_000, Int?.none, false),
        (Int?.some(1_000), Int?.none, GatewayReasoning(budgetTokens: 10_000), 1_000, Int?.none, false),
        (Int?.some(1_000), Int?.some(8_000), GatewayReasoning(effort: "high"), 1_000, Int?.none, false),
        (Int?.some(6_000), Int?.none, GatewayReasoning(effort: "high"), 6_000, Int?.some(3_000), false),
        (Int?.none, Int?.some(8_000), GatewayReasoning(effort: "high"), 8_000, Int?.some(4_000), false),
        (Int?.none, Int?.none, GatewayReasoning(budgetTokens: 10_000), 14_096, Int?.some(10_000), true),
        (Int?.some(2_000), Int?.some(1_024), GatewayReasoning(budgetTokens: 5_000), 2_000, Int?.none, false),
        (Int?.some(32_000), Int?.none, GatewayReasoning(effort: "medium"), 32_000, Int?.some(10_000), false),
        (Int?.some(16_000), Int?.none, GatewayReasoning(effort: "none"), 16_000, Int?.none, false),
        (Int?.some(4_000), Int?.none, GatewayReasoning(budgetTokens: 500), 4_000, Int?.some(1_024), false),
        (Int?.none, Int?.none, GatewayReasoning(effort: "low"), 8_192, Int?.some(4_096), true),
    ])
    func budgets(maxOutput: Int?, cap: Int?, reasoning: GatewayReasoning?, maxTokens: Int, budget: Int?, fallback: Bool) {
        let request = GatewayCanonicalRequest(model: "m", maxOutputTokens: maxOutput, reasoning: reasoning)
        let definition = cap.map { GatewayModelDefinition(model: "m", maxOutputTokens: $0) }
        let encoded = AnthropicMessagesCodec.encodeRequest(request, definition: definition)
        #expect(encoded.body["max_tokens"]?.int == maxTokens)
        #expect(encoded.body["thinking"]?["budget_tokens"]?.int == budget)
        #expect(encoded.body["thinking"]?["type"]?.string == (budget == nil ? nil : "enabled"))
        #expect(encoded.notes.contains { $0.contains("max_tokens 8192") } == fallback)
        if let budget { #expect(budget < maxTokens) }
    }

    @Test("with thinking on, temperature is sent only when it is exactly 1 and top_p is left out", arguments: [
        (0.5, false),
        (1.0, true),
    ])
    func samplingWithThinking(temperature: Double, kept: Bool) {
        let request = GatewayCanonicalRequest(
            model: "m",
            maxOutputTokens: 20_000,
            temperature: temperature,
            topP: 0.9,
            reasoning: GatewayReasoning(budgetTokens: 2_000)
        )
        let encoded = AnthropicMessagesCodec.encodeRequest(request, definition: nil)
        #expect((encoded.body["temperature"] != nil) == kept)
        #expect(encoded.body["top_p"] == nil)
        #expect(encoded.notes.contains { $0.contains("top_p") })
        #expect(encoded.notes.contains { $0.contains("temperature") } == !kept)
    }

    @Test("without thinking, temperature and top_p pass through")
    func samplingWithoutThinking() {
        let request = GatewayCanonicalRequest(model: "m", maxOutputTokens: 10, temperature: 0.2, topP: 0.9)
        let encoded = AnthropicMessagesCodec.encodeRequest(request, definition: nil)
        #expect(encoded.body["temperature"] == .number("0.2"))
        #expect(encoded.body["top_p"] == .number("0.9"))
    }

    @Test("thinking types decode to the canonical reasoning", arguments: [
        (#"{"type":"enabled","budget_tokens":3000}"#, "null", GatewayReasoning?.some(GatewayReasoning(budgetTokens: 3_000))),
        (#"{"type":"adaptive"}"#, "null", GatewayReasoning?.some(GatewayReasoning(effort: "medium"))),
        (#"{"type":"adaptive"}"#, #"{"effort":"high"}"#, GatewayReasoning?.some(GatewayReasoning(effort: "high"))),
        (#"{"type":"disabled"}"#, "null", GatewayReasoning?.none),
        ("null", #"{"effort":"low"}"#, GatewayReasoning?.some(GatewayReasoning(effort: "low"))),
    ])
    func reasoningDecodes(thinking: String, outputConfig: String, reasoning: GatewayReasoning?) throws {
        let text = #"{"model":"m","max_tokens":1,"messages":[],"thinking":"# + thinking + #","output_config":"# + outputConfig + "}"
        let request = try AnthropicMessagesCodec.decodeRequest(try json(text))
        #expect(request.reasoning == reasoning)
    }

    @Test("a request without model or messages is rejected")
    func rejectsIncomplete() throws {
        #expect(throws: GatewayTranslationError.missing("model")) {
            try AnthropicMessagesCodec.decodeRequest(try json(#"{"messages":[]}"#))
        }
        #expect(throws: GatewayTranslationError.missing("messages")) {
            try AnthropicMessagesCodec.decodeRequest(try json(#"{"model":"m"}"#))
        }
        #expect(throws: GatewayTranslationError.invalidJSON) {
            try AnthropicMessagesCodec.decodeRequest(.array([]))
        }
    }
}

@Suite("Anthropic Messages response codec", .tags(.agentProtocol))
struct GatewayAnthropicResponseCodecTests {
    static let body = #"""
    {"id":"msg_01","type":"message","role":"assistant","model":"claude-opus-5","content":[\#
    {"type":"thinking","thinking":"Two files.","signature":"sig-9"},\#
    {"type":"text","text":"Reading both."},\#
    {"type":"tool_use","id":"toolu_a","name":"read_file","input":{"path":"a.txt"}},\#
    {"type":"tool_use","id":"toolu_b","name":"read_file","input":{"path":"b.txt"}}],\#
    "stop_reason":"tool_use","stop_sequence":null,\#
    "usage":{"input_tokens":12,"cache_creation_input_tokens":100,"cache_read_input_tokens":2000,"output_tokens":57}}
    """#

    static let expected = GatewayCanonicalResponse(
        id: "msg_01",
        model: "claude-opus-5",
        parts: [
            .thinking(text: "Two files.", signature: "sig-9", origin: .anthropicMessages),
            .text("Reading both."),
            .toolCall(id: "toolu_a", name: "read_file", arguments: #"{"path":"a.txt"}"#),
            .toolCall(id: "toolu_b", name: "read_file", arguments: #"{"path":"b.txt"}"#),
        ],
        stop: .toolUse,
        usage: GatewayUsage(freshInput: 12, cacheRead: 2_000, cacheWrite: 100, output: 57)
    )

    @Test("a response with thinking, text, two parallel tool calls and cache usage decodes")
    func decodes() throws {
        #expect(try AnthropicMessagesCodec.decodeResponse(try json(Self.body)) == Self.expected)
    }

    @Test("encoding the canonical response gives the Anthropic body back")
    func encodes() throws {
        let encoded = AnthropicMessagesCodec.encodeResponse(Self.expected, request: GatewayCanonicalRequest(model: "x"))
        #expect(encoded == (try json(Self.body)))
    }

    @Test("a foreign thinking signature comes back wrapped and a custom tool call is an ordinary tool_use")
    func encodesForeign() {
        let response = GatewayCanonicalResponse(
            id: "",
            model: "",
            parts: [
                .thinking(text: "t", signature: "enc", origin: .openAIResponses),
                .toolCall(id: "c1", name: "apply_patch", arguments: GatewayTool.customArguments("diff"), kind: .custom),
            ],
            stop: .other("content_filter"),
            usage: GatewayUsage()
        )
        let encoded = AnthropicMessagesCodec.encodeResponse(response, request: GatewayCanonicalRequest(model: "fallback"))
        #expect(encoded["model"]?.string == "fallback")
        #expect(encoded["id"]?.string?.hasPrefix("msg_") == true)
        #expect(encoded["content"]?[0]?["signature"]?.string == "udgw:openai_responses:enc")
        #expect(encoded["content"]?[1] == .fields([
            "type": .string("tool_use"),
            "id": .string("c1"),
            "name": .string("apply_patch"),
            "input": .fields(["input": .string("diff")]),
        ]))
        #expect(encoded["stop_reason"]?.string == "end_turn")
    }

    @Test("stop reasons map both ways", arguments: [
        ("end_turn", GatewayStopReason.endTurn),
        ("max_tokens", GatewayStopReason.maxTokens),
        ("tool_use", GatewayStopReason.toolUse),
        ("stop_sequence", GatewayStopReason.stopSequence("END")),
        ("refusal", GatewayStopReason.refusal),
        ("pause_turn", GatewayStopReason.other("pause_turn")),
    ])
    func stopReasons(wire: String, stop: GatewayStopReason) {
        let sequence: String? = wire == "stop_sequence" ? "END" : nil
        #expect(AnthropicMessagesCodec.stopReason(wire, sequence: sequence) == stop)
        let back = AnthropicMessagesCodec.wireStopReason(stop)
        #expect(back.reason == wire)
        #expect(back.sequence == sequence)
    }

    @Test("an Anthropic error body decodes to its type and message")
    func decodesError() {
        let body = Data(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#.utf8)
        #expect(AnthropicMessagesCodec.decodeError(status: 529, body: body)
            == GatewayUpstreamError(status: 529, kind: "overloaded_error", message: "Overloaded"))
    }

    @Test("a body that is not an Anthropic error falls back to its text, cut at 2,000 characters")
    func decodesRawError() {
        let long = String(repeating: "x", count: 2_500)
        let error = AnthropicMessagesCodec.decodeError(status: 502, body: Data(long.utf8))
        #expect(error.message.count == 2_000)
        #expect(error.kind.isEmpty)
        #expect(AnthropicMessagesCodec.decodeError(status: 503, body: Data()).message.contains("503"))
    }

    @Test("an error encodes with its kind, or a type taken from the status", arguments: [
        (400, "", "invalid_request_error"),
        (401, "", "authentication_error"),
        (402, "", "billing_error"),
        (403, "", "permission_error"),
        (404, "", "not_found_error"),
        (413, "", "request_too_large"),
        (429, "", "rate_limit_error"),
        (529, "", "overloaded_error"),
        (500, "", "api_error"),
        (418, "custom_kind", "custom_kind"),
    ])
    func encodesError(status: Int, kind: String, type: String) {
        let encoded = AnthropicMessagesCodec.encodeError(GatewayUpstreamError(status: status, kind: kind, message: "m"))
        #expect(encoded == .fields([
            "type": .string("error"),
            "error": .fields(["type": .string(type), "message": .string("m")]),
        ]))
    }
}

@Suite("Anthropic Messages stream codec", .tags(.agentProtocol))
struct GatewayAnthropicStreamCodecTests {
    static let recorded = [
        #"{"type":"message_start","message":{"id":"msg_01","type":"message","role":"assistant","model":"claude-opus-5","content":[],"stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":12,"cache_creation_input_tokens":100,"cache_read_input_tokens":2000,"output_tokens":1}}}"#,
        #"{"type":"ping"}"#,
        #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Two "}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"files."}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig-9"}}"#,
        #"{"type":"content_block_stop","index":0}"#,
        #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
        #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Reading "}}"#,
        #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"both."}}"#,
        #"{"type":"content_block_stop","index":1}"#,
        #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_a","name":"read_file","input":{}}}"#,
        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":""}}"#,
        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"pa"}}"#,
        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"th\":\"a.t"}}"#,
        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"xt\"}"}}"#,
        #"{"type":"content_block_stop","index":2}"#,
        #"{"type":"content_block_start","index":3,"content_block":{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{}}}"#,
        #"{"type":"content_block_delta","index":3,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"x\"}"}}"#,
        #"{"type":"content_block_stop","index":3}"#,
        #"{"type":"content_block_start","index":4,"content_block":{"type":"tool_use","id":"toolu_b","name":"read_file","input":{}}}"#,
        #"{"type":"content_block_delta","index":4,"delta":{"type":"input_json_delta","partial_json":"{\"path\":\"b."}}"#,
        #"{"type":"content_block_delta","index":4,"delta":{"type":"input_json_delta","partial_json":"txt\"}"}}"#,
        #"{"type":"content_block_stop","index":4}"#,
        #"{"type":"message_delta","delta":{"stop_reason":"tool_use","stop_sequence":null},"usage":{"output_tokens":57}}"#,
        #"{"type":"message_stop"}"#,
    ]

    @Test("a recorded event sequence assembles into the expected response")
    func decodesRecorded() throws {
        var events = try Self.recorded.map(sse)
        events.insert(ServerSentEvent(event: "content_block_delta", data: "{not json"), at: 5)
        #expect(assemble(events) == GatewayAnthropicResponseCodecTests.expected)
    }

    @Test("an error event becomes a failure with the status its type implies", arguments: [
        ("overloaded_error", 529),
        ("rate_limit_error", 429),
        ("api_error", 500),
    ])
    func decodesErrorEvent(kind: String, status: Int) throws {
        var decoder = AnthropicMessagesCodec.makeStreamDecoder()
        let event = try sse(#"{"type":"error","error":{"type":""# + kind + #"","message":"busy"}}"#)
        #expect(decoder.decode(event) == [.failure(status: status, kind: kind, message: "busy")])
    }

    @Test("a malformed event is skipped and decoding carries on")
    func skipsMalformed() throws {
        var decoder = AnthropicMessagesCodec.makeStreamDecoder()
        #expect(decoder.decode(ServerSentEvent(event: "content_block_delta", data: "{\"type\":")).isEmpty)
        #expect(decoder.decode(ServerSentEvent(data: "[1,2]")).isEmpty)
        let start = try sse(#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":"hi"}}"#)
        #expect(decoder.decode(start) == [.textDelta("hi")])
    }

    static let canonical: [GatewayStreamEvent] = [
        .start(id: "msg_02", model: "claude-opus-5"),
        .thinkingDelta("Plan "),
        .thinkingDelta("it."),
        .thinkingSignature("sig-2"),
        .textDelta("Looking."),
        .toolCallStart(index: 0, id: "call_a", name: "read_file"),
        .toolCallStart(index: 1, id: "call_b", name: "grep"),
        .toolCallDelta(index: 0, arguments: #"{"path":"#),
        .toolCallDelta(index: 1, arguments: #"{"q":"#),
        .toolCallDelta(index: 0, arguments: #""a.txt"}"#),
        .toolCallDelta(index: 1, arguments: #""x"}"#),
        .usage(GatewayUsage(freshInput: 5, cacheRead: 10, cacheWrite: 3)),
        .usage(GatewayUsage(output: 40)),
        .finish(.toolUse),
    ]

    @Test("the encoder output parses back through the decoder to the same response, with interleaved tool deltas")
    func encoderRoundTrip() {
        var direct = GatewayResponseAssembler(origin: .anthropicMessages)
        for event in Self.canonical { direct.add(event) }
        let expected = direct.response()
        let events = encode(Self.canonical)
        #expect(assemble(events) == expected)
        #expect(expected.parts.count == 4)
        #expect(events.allSatisfy { $0.event == GatewayJSON.parse($0.data)?["type"]?.string })
    }

    @Test("the encoder keeps one block open at a time with indexes in order, and closes thinking with a signature")
    func encoderStructure() {
        let types = payloads(encode(Self.canonical)).map { payload in
            [payload["type"]?.string, payload["index"]?.int.map(String.init), payload["delta"]?["type"]?.string]
                .compactMap(\.self)
                .joined(separator: " ")
        }
        #expect(types == [
            "message_start",
            "content_block_start 0",
            "content_block_delta 0 thinking_delta",
            "content_block_delta 0 thinking_delta",
            "content_block_delta 0 signature_delta",
            "content_block_stop 0",
            "content_block_start 1",
            "content_block_delta 1 text_delta",
            "content_block_stop 1",
            "content_block_start 2",
            "content_block_delta 2 input_json_delta",
            "content_block_delta 2 input_json_delta",
            "content_block_stop 2",
            "content_block_start 3",
            "content_block_delta 3 input_json_delta",
            "content_block_stop 3",
            "message_delta",
            "message_stop",
        ])
    }

    @Test("message_delta carries the stop reason and the remembered usage")
    func encoderMessageDelta() throws {
        let delta = try #require(payloads(encode(Self.canonical)).first { $0["type"]?.string == "message_delta" })
        #expect(delta == .fields([
            "type": .string("message_delta"),
            "delta": .fields(["stop_reason": .string("tool_use"), "stop_sequence": .null]),
            "usage": .fields([
                "input_tokens": .integer(5),
                "cache_creation_input_tokens": .integer(3),
                "cache_read_input_tokens": .integer(10),
                "output_tokens": .integer(40),
            ]),
        ]))
    }

    @Test("a signature from another protocol is wrapped, and a thinking block without one still gets the field", arguments: [
        (GatewayWireProtocol.openAIResponses, Optional("enc"), "udgw:openai_responses:enc"),
        (GatewayWireProtocol.anthropicMessages, String?.none, ""),
        (GatewayWireProtocol.gemini, String?.none, "udgw:gemini:"),
    ])
    func encoderSignature(origin: GatewayWireProtocol, signature: String?, wrapped: String) {
        var events: [GatewayStreamEvent] = [.thinkingDelta("t")]
        if let signature { events.append(.thinkingSignature(signature)) }
        let signatures = payloads(encode(events, origin: origin)).compactMap { $0["delta"]?["signature"]?.string }
        #expect(signatures == [wrapped])
    }

    @Test("finish without a .finish event or a .start still opens and terminates the message cleanly")
    func finishWithoutFinish() {
        let out = payloads(encode([.textDelta("x")]))
        #expect(out.map { $0["type"]?.string } == [
            "message_start", "content_block_start", "content_block_delta", "content_block_stop", "message_delta", "message_stop",
        ])
        #expect(out[0]["message"]?["model"]?.string == "claude-opus-5")
        #expect(out[0]["message"]?["id"]?.string?.hasPrefix("msg_") == true)
        #expect(out[4]["delta"]?["stop_reason"]?.string == "end_turn")
    }

    @Test("a failure emits one error event and nothing after it, finish included")
    func failureEnds() {
        var encoder = AnthropicMessagesCodec.makeStreamEncoder(request: GatewayCanonicalRequest(model: "m"))
        let first = encoder.encode(.start(id: "msg_x", model: "m"))
        let error = encoder.encode(.failure(status: 529, kind: "overloaded_error", message: "busy"))
        let later = encoder.encode(.textDelta("ignored"))
        let end = encoder.finish()
        #expect(first.map(\.event) == ["message_start"])
        #expect(error == [ServerSentEvent(
            event: "error",
            data: #"{"type":"error","error":{"type":"overloaded_error","message":"busy"}}"#
        )])
        #expect(later.isEmpty)
        #expect(end.isEmpty)
    }

    @Test("redacted thinking is a complete block of its own and round trips")
    func redactedThinking() {
        let events = encode([.redactedThinking("enc"), .textDelta("ok"), .finish(.endTurn)])
        #expect(assemble(events).parts == [.redactedThinking(data: "enc", origin: .anthropicMessages), .text("ok")])
    }
}
