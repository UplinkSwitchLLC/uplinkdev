import Foundation
import Testing
@testable import Core

private func body(_ text: String) throws -> GatewayJSON {
    try #require(GatewayJSON.parse(text))
}

private func decodeRequest(_ text: String) throws -> GatewayCanonicalRequest {
    try OpenAIResponsesCodec.decodeRequest(body(text))
}

private func event(_ json: String) -> ServerSentEvent {
    ServerSentEvent(event: GatewayJSON.parse(json)?["type"]?.string, data: json)
}

private let patch = """
*** Begin Patch
*** Update File: Sources/a.swift
@@
-let s = "old"
+let s = "new \\"quoted\\"\tand a tab"
*** End Patch

"""

@Suite("OpenAI Responses request decoding", .tags(.agentProtocol))
struct GatewayOpenAIResponsesDecodingTests {
    @Test("instructions become the first system part and a string input is one user message")
    func instructionsAndStringInput() throws {
        let request = try decodeRequest(#"{"model":"gpt-5","instructions":"Be brief.","input":"Hello","stream":true,"store":false}"#)
        #expect(request.model == "gpt-5")
        #expect(request.system == [.text("Be brief.")])
        #expect(request.messages == [GatewayMessage(role: .user, parts: [.text("Hello")])])
        #expect(request.stream)
        #expect(request.notes.isEmpty)
    }

    @Test("every content part shape decodes to the canonical part it means", arguments: [
        (#"{"role":"user","content":"plain"}"#, GatewayPart.text("plain")),
        (#"{"type":"message","role":"user","content":[{"type":"input_text","text":"hi","cache_control":{"type":"ephemeral"}}]}"#,
         GatewayPart.text("hi", cache: .fields(["type": .string("ephemeral")]))),
        (#"{"role":"user","content":[{"type":"input_image","image_url":"data:image/png;base64,AAAA","detail":"high"}]}"#,
         GatewayPart.image(.base64(mediaType: "image/png", data: "AAAA"))),
        (#"{"role":"user","content":[{"type":"input_image","image_url":"https://example.com/a.png"}]}"#,
         GatewayPart.image(.url("https://example.com/a.png"))),
        (#"{"role":"assistant","content":[{"type":"refusal","refusal":"No."}]}"#, GatewayPart.text("No.")),
        (#"{"role":"assistant","content":[{"type":"output_text","text":"Done","annotations":[]}]}"#, GatewayPart.text("Done")),
    ])
    func contentParts(item: String, expected: GatewayPart) throws {
        let request = try decodeRequest(#"{"model":"m","input":["# + item + "]}")
        #expect(request.messages.first?.parts == [expected])
    }

    @Test("a message, its function calls and its reasoning form one assistant turn, and outputs form one user turn")
    func grouping() throws {
        let request = try decodeRequest(#"""
        {"model":"m","input":[
          {"type":"message","role":"developer","content":"Rules"},
          {"type":"message","role":"user","content":"List files"},
          {"type":"reasoning","id":"rs_1","summary":[{"type":"summary_text","text":"one"},{"type":"summary_text","text":"two"}],"encrypted_content":"enc"},
          {"type":"message","role":"assistant","content":[{"type":"output_text","text":"Looking"}]},
          {"type":"function_call","id":"fc_1","call_id":"call_1","name":"ls","arguments":"{\"path\":\".\"}"},
          {"type":"function_call","call_id":"call_2","name":"pwd","arguments":""},
          {"type":"function_call_output","call_id":"call_1","output":"a.txt"},
          {"type":"function_call_output","call_id":"call_2","output":[{"type":"input_text","text":"/tmp"}]},
          {"type":"message","role":"user","content":"and then?"},
          {"type":"message","role":"assistant","content":"Finished"},
          {"type":"message","role":"system","content":"Later rule"}
        ]}
        """#)
        #expect(request.system == [.text("Rules")])
        #expect(request.messages == [
            GatewayMessage(role: .user, parts: [.text("List files")]),
            GatewayMessage(role: .assistant, parts: [
                .thinking(text: "one\n\ntwo", signature: "enc", origin: .openAIResponses),
                .text("Looking"),
                .toolCall(id: "call_1", name: "ls", arguments: #"{"path":"."}"#),
                .toolCall(id: "call_2", name: "pwd", arguments: ""),
            ]),
            GatewayMessage(role: .user, parts: [
                .toolResult(id: "call_1", content: [.text("a.txt")]),
                .toolResult(id: "call_2", content: [.text("/tmp")]),
                .text("and then?"),
            ]),
            GatewayMessage(role: .assistant, parts: [.text("Finished")]),
            GatewayMessage(role: .system, parts: [.text("Later rule")]),
        ])
    }

    @Test("a reasoning item with no summary takes its text from the raw reasoning content")
    func reasoningContent() throws {
        let request = try decodeRequest(#"""
        {"model":"m","input":[{"type":"reasoning","summary":[],"content":[{"type":"reasoning_text","text":"raw"}]}]}
        """#)
        #expect(request.messages.first?.parts == [.thinking(text: "raw", signature: nil, origin: .openAIResponses)])
    }

    @Test("reasoning tagged by another protocol comes back with that origin and its inner signature")
    func foreignReasoning() throws {
        let wrapped = GatewaySignature.wrap("sig-a", origin: .anthropicMessages, for: .openAIResponses)
        let request = try decodeRequest(#"{"model":"m","input":[{"type":"reasoning","summary":[{"type":"summary_text","text":"t"}],"encrypted_content":"\#(wrapped)"}]}"#)
        #expect(request.messages.first?.parts == [.thinking(text: "t", signature: "sig-a", origin: .anthropicMessages)])
    }

    @Test("a custom tool call and its output decode as custom parts with the input wrapped as arguments")
    func customToolCall() throws {
        let item = GatewayJSON.fields([
            "type": .string("custom_tool_call"),
            "call_id": .string("call_p"),
            "name": .string("apply_patch"),
            "input": .string(patch),
        ])
        let output = #"{"type":"custom_tool_call_output","call_id":"call_p","output":"Success"}"#
        let request = try decodeRequest(#"{"model":"m","input":["# + item.text + "," + output + "]}")
        #expect(request.messages == [
            GatewayMessage(role: .assistant, parts: [
                .toolCall(id: "call_p", name: "apply_patch", arguments: GatewayTool.customArguments(patch), kind: .custom),
            ]),
            GatewayMessage(role: .user, parts: [.toolResult(id: "call_p", content: [.text("Success")], kind: .custom)]),
        ])
        guard case .toolCall(_, _, let arguments, _, _) = request.messages[0].parts[0] else {
            Issue.record("expected a tool call")
            return
        }
        #expect(GatewayTool.customInput(from: arguments) == patch)
    }

    @Test("a function tool is flat and keeps the key order of its parameters")
    func functionToolKeyOrder() throws {
        let parameters = #"{"type":"object","properties":{"zeta":{"type":"string"},"alpha":{"type":"integer"},"mid":{"type":"boolean"}},"required":["zeta"],"additionalProperties":false}"#
        let request = try decodeRequest(#"{"model":"m","input":"x","tools":[{"type":"function","name":"run","description":"Runs","parameters":"# + parameters + #","strict":true}]}"#)
        let tool = try #require(request.tools.first)
        #expect(tool.name == "run")
        #expect(tool.description == "Runs")
        #expect(tool.strict == true)
        #expect(tool.kind == .function)
        #expect(tool.schema.text == parameters)
    }

    @Test("a custom tool keeps its description, takes the custom schema and notes its format once")
    func customTool() throws {
        let request = try decodeRequest(#"""
        {"model":"m","input":"x","tools":[{"type":"custom","name":"apply_patch","description":"Edit files","format":{"type":"grammar","syntax":"lark","definition":"start: x"}}]}
        """#)
        #expect(request.tools == [
            GatewayTool(name: "apply_patch", description: "Edit files", schema: GatewayTool.customInputSchema, kind: .custom),
        ])
        #expect(request.customToolNames == ["apply_patch"])
        #expect(request.notes == ["left out the input format of custom tools: apply_patch"])
    }

    @Test("hosted tools are left out and noted by type")
    func hostedTools() throws {
        let request = try decodeRequest(#"""
        {"model":"m","input":"x","tools":[{"type":"web_search"},{"type":"function","name":"f","parameters":{}},{"type":"file_search"},{"type":"local_shell"},{"type":"mcp","server_label":"s"},{"type":"web_search"}]}
        """#)
        #expect(request.tools.map(\.name) == ["f"])
        #expect(request.notes == ["left out hosted tools: web_search, file_search, local_shell, mcp"])
    }

    @Test("previous_response_id cannot be translated")
    func previousResponse() throws {
        #expect(throws: GatewayTranslationError.unsupported(
            "previous_response_id cannot be translated to another protocol: send the whole conversation, with store set to false."
        )) {
            try decodeRequest(#"{"model":"m","input":"x","previous_response_id":"resp_1"}"#)
        }
    }

    @Test("a body without a model or that is not an object is refused")
    func refusals() throws {
        #expect(throws: GatewayTranslationError.missing("model")) { try decodeRequest(#"{"input":"x"}"#) }
        #expect(throws: GatewayTranslationError.invalidJSON) { try decodeRequest("[1]") }
    }

    @Test("unknown keys, a response format and unknown item types are named in notes while known extras pass silently")
    func notes() throws {
        let request = try decodeRequest(#"""
        {"model":"m","input":[{"type":"local_shell_call","call_id":"c"},{"type":"web_search_call","id":"w"},{"type":"item_reference","id":"i"},{"role":"user","content":[{"type":"input_file","file_id":"f"}]}],
         "text":{"format":{"type":"json_schema","name":"x","schema":{}},"verbosity":"low"},"include":["reasoning.encrypted_content"],
         "prompt_cache_key":"k","service_tier":"auto","metadata":{},"user":"u","truncation":"auto","store":false,"frobnicate":1,"background":false}
        """#)
        #expect(request.notes == [
            "left out input items: local_shell_call, web_search_call, item_reference, input_file",
            "left out text.format json_schema: the canonical form holds no response format",
            "left out: frobnicate, background",
        ])
    }

    @Test("tool_choice maps every shape", arguments: [
        (#""auto""#, GatewayToolChoice?.some(.automatic)),
        (#""none""#, GatewayToolChoice?.some(GatewayToolChoice.none)),
        (#""required""#, GatewayToolChoice?.some(.required)),
        (#"{"type":"function","name":"f"}"#, GatewayToolChoice?.some(.tool("f"))),
        (#"{"type":"custom","name":"apply_patch"}"#, GatewayToolChoice?.some(.tool("apply_patch"))),
        (#"{"type":"web_search"}"#, GatewayToolChoice?.none),
    ])
    func toolChoice(wire: String, expected: GatewayToolChoice?) throws {
        let request = try decodeRequest(#"{"model":"m","input":"x","tool_choice":"# + wire + "}")
        #expect(request.toolChoice == expected)
    }

    @Test("sampling, limits and reasoning settings are carried")
    func settings() throws {
        let request = try decodeRequest(#"""
        {"model":"m","input":"x","max_output_tokens":500,"temperature":0.5,"top_p":0.9,"parallel_tool_calls":false,"reasoning":{"effort":"high","summary":"detailed"}}
        """#)
        #expect(request.maxOutputTokens == 500)
        #expect(request.temperature == 0.5)
        #expect(request.topP == 0.9)
        #expect(request.parallelToolCalls == false)
        #expect(request.reasoning == GatewayReasoning(effort: "high", summary: "detailed"))
    }
}

@Suite("OpenAI Responses request encoding", .tags(.agentProtocol))
struct GatewayOpenAIResponsesEncodingTests {
    private let request = GatewayCanonicalRequest(
        model: "gpt-5",
        system: [.text("One"), .text("Two")],
        messages: [
            GatewayMessage(role: .user, parts: [
                .text("Look", cache: .fields(["type": .string("ephemeral")])),
                .image(.base64(mediaType: "image/png", data: "AAAA")),
            ]),
            GatewayMessage(role: .assistant, parts: [
                .thinking(text: "plan", signature: "enc-1", origin: .openAIResponses),
                .thinking(text: "foreign", signature: "sig", origin: .anthropicMessages),
                .text("Calling"),
                .toolCall(id: "call_1", name: "ls", arguments: ""),
                .toolCall(id: "call_2", name: "apply_patch", arguments: GatewayTool.customArguments(patch), kind: .custom),
            ]),
            GatewayMessage(role: .user, parts: [
                .toolResult(id: "call_1", content: [.text("a"), .text("b")]),
                .toolResult(id: "call_2", content: [.text("Success")], kind: .custom),
                .toolResult(id: "call_3", content: [.text("see"), .image(.url("https://x/y.png"))]),
            ]),
        ],
        tools: [
            GatewayTool(name: "ls", description: "List", schema: .fields(["type": .string("object"), "properties": .object([])]), strict: true),
            GatewayTool(name: "apply_patch", description: "Patch", schema: GatewayTool.customInputSchema, kind: .custom),
        ],
        toolChoice: .tool("apply_patch"),
        maxOutputTokens: 900,
        stop: ["END"],
        reasoning: GatewayReasoning(budgetTokens: 20_000),
        stream: true
    )

    @Test("the whole conversation encodes to Responses input items")
    func items() throws {
        let encoded = OpenAIResponsesCodec.encodeRequest(request, definition: nil)
        let expected = try body(#"""
        [{"type":"message","role":"user","content":[{"type":"input_text","text":"Look","cache_control":{"type":"ephemeral"}},{"type":"input_image","image_url":"data:image/png;base64,AAAA"}]},
         {"type":"reasoning","summary":[{"type":"summary_text","text":"plan"}],"encrypted_content":"enc-1"},
         {"type":"message","role":"assistant","content":[{"type":"output_text","text":"Calling"}]},
         {"type":"function_call","call_id":"call_1","name":"ls","arguments":"{}"},
         {"type":"custom_tool_call","call_id":"call_2","name":"apply_patch","input":\#(GatewayJSON.string(patch).text)},
         {"type":"function_call_output","call_id":"call_1","output":"a\nb"},
         {"type":"custom_tool_call_output","call_id":"call_2","output":"Success"},
         {"type":"function_call_output","call_id":"call_3","output":[{"type":"input_text","text":"see"},{"type":"input_image","image_url":"https://x/y.png"}]}]
        """#)
        #expect(encoded.body["input"] == expected)
        #expect(encoded.body["input"]?[4]?["input"]?.string == patch)
        #expect(encoded.body["instructions"] == .string("One\n\nTwo"))
    }

    @Test("store is false, encrypted reasoning is included and the effort comes from the budget")
    func settings() throws {
        let encoded = OpenAIResponsesCodec.encodeRequest(request, definition: nil)
        #expect(encoded.body["store"] == .bool(false))
        #expect(encoded.body["stream"] == .bool(true))
        #expect(encoded.body["include"] == .array([.string("reasoning.encrypted_content")]))
        #expect(encoded.body["reasoning"] == .fields(["effort": .string("high"), "summary": .string("auto")]))
        #expect(encoded.body["max_output_tokens"] == .integer(900))
        #expect(encoded.body["tool_choice"] == .fields(["type": .string("custom"), "name": .string("apply_patch")]))
        #expect(encoded.notes == [
            "left out reasoning that did not come from OpenAI Responses with encrypted content",
            "left out stop sequences: the Responses API has none",
        ])
    }

    @Test("tools encode flat and a custom tool goes back to its own shape")
    func tools() throws {
        let encoded = OpenAIResponsesCodec.encodeRequest(request, definition: nil)
        let expected = try body(#"""
        [{"type":"function","name":"ls","description":"List","parameters":{"type":"object","properties":{}},"strict":true},
         {"type":"custom","name":"apply_patch","description":"Patch"}]
        """#)
        #expect(encoded.body["tools"] == expected)
    }

    @Test("a model without reasoning support gets no reasoning settings")
    func noReasoning() {
        let definition = GatewayModelDefinition(model: "gpt-5", supportsReasoning: false)
        let encoded = OpenAIResponsesCodec.encodeRequest(request, definition: definition)
        #expect(encoded.body["reasoning"] == nil)
        #expect(encoded.body["include"] == nil)
        #expect(encoded.notes.contains("left out reasoning: the model does not support it"))
    }

    @Test("a decoded Codex request encodes back to the same items")
    func roundTrip() throws {
        let original = try body(#"""
        {"model":"gpt-5","instructions":"Sys","input":[
          {"type":"message","role":"user","content":[{"type":"input_text","text":"hi"}]},
          {"type":"reasoning","summary":[{"type":"summary_text","text":"s"}],"encrypted_content":"e"},
          {"type":"function_call","call_id":"c1","name":"f","arguments":"{\"a\":1}"},
          {"type":"function_call_output","call_id":"c1","output":"ok"}
        ],"stream":true,"store":false,"reasoning":{"effort":"medium","summary":"auto"},"include":["reasoning.encrypted_content"]}
        """#)
        let canonical = try OpenAIResponsesCodec.decodeRequest(original)
        let encoded = OpenAIResponsesCodec.encodeRequest(canonical, definition: nil)
        #expect(encoded.body["input"] == original["input"])
        #expect(encoded.body["instructions"] == original["instructions"])
        #expect(encoded.body["reasoning"] == original["reasoning"])
        #expect(encoded.notes.isEmpty)
    }
}

@Suite("OpenAI Responses response codec", .tags(.agentProtocol))
struct GatewayOpenAIResponsesResponseTests {
    @Test("a response with reasoning, text and two calls decodes with the cached tokens split out")
    func decode() throws {
        let response = try OpenAIResponsesCodec.decodeResponse(body(#"""
        {"id":"resp_1","object":"response","status":"completed","model":"gpt-5","output":[
          {"type":"reasoning","id":"rs_1","summary":[{"type":"summary_text","text":"think"}],"encrypted_content":"enc"},
          {"type":"message","id":"msg_1","status":"completed","role":"assistant","content":[{"type":"output_text","text":"Hi","annotations":[]}]},
          {"type":"function_call","id":"fc_1","call_id":"c1","name":"a","arguments":"{\"x\":1}","status":"completed"},
          {"type":"function_call","id":"fc_2","call_id":"c2","name":"b","arguments":"{}","status":"completed"}
        ],"usage":{"input_tokens":1000,"input_tokens_details":{"cached_tokens":800},"output_tokens":50,"output_tokens_details":{"reasoning_tokens":20},"total_tokens":1050}}
        """#))
        #expect(response == GatewayCanonicalResponse(
            id: "resp_1",
            model: "gpt-5",
            parts: [
                .thinking(text: "think", signature: "enc", origin: .openAIResponses),
                .text("Hi"),
                .toolCall(id: "c1", name: "a", arguments: #"{"x":1}"#),
                .toolCall(id: "c2", name: "b", arguments: "{}"),
            ],
            stop: .toolUse,
            usage: GatewayUsage(freshInput: 200, cacheRead: 800, output: 50, reasoning: 20)
        ))
    }

    @Test("the stop reason follows status, calls and refusals", arguments: [
        (#"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[]}"#, GatewayStopReason.maxTokens),
        (#"{"status":"completed","output":[{"type":"custom_tool_call","call_id":"c","name":"p","input":"x"}]}"#, GatewayStopReason.toolUse),
        (#"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"no"}]}]}"#, GatewayStopReason.refusal),
        (#"{"status":"completed","output":[]}"#, GatewayStopReason.endTurn),
    ])
    func stop(json: String, expected: GatewayStopReason) throws {
        #expect(try OpenAIResponsesCodec.decodeResponse(body(json)).stop == expected)
    }

    @Test("a canonical response encodes to the Responses object a client reads")
    func encode() throws {
        let request = GatewayCanonicalRequest(model: "m", tools: [
            GatewayTool(name: "apply_patch", schema: GatewayTool.customInputSchema, kind: .custom),
        ])
        let response = GatewayCanonicalResponse(
            id: "msg_abc",
            model: "claude",
            parts: [
                .thinking(text: "t", signature: "sig", origin: .anthropicMessages),
                .text("A"),
                .text("B"),
                .toolCall(id: "c1", name: "apply_patch", arguments: GatewayTool.customArguments(patch)),
                .toolCall(id: "c2", name: "ls", arguments: "{}"),
            ],
            stop: .toolUse,
            usage: GatewayUsage(freshInput: 10, cacheRead: 90, output: 5, reasoning: 2)
        )
        let encoded = OpenAIResponsesCodec.encodeResponse(response, request: request)
        #expect(encoded["id"] == .string("resp_msg_abc"))
        #expect(encoded["object"] == .string("response"))
        #expect(encoded["status"] == .string("completed"))
        let output = try #require(encoded["output"]?.items)
        #expect(output.map { $0["type"]?.string } == ["reasoning", "message", "custom_tool_call", "function_call"])
        #expect(output[0]["encrypted_content"] == .string(GatewaySignature.wrap("sig", origin: .anthropicMessages, for: .openAIResponses)))
        #expect(output[1]["content"]?.items?.compactMap { $0["text"]?.string } == ["A", "B"])
        #expect(output[2]["input"] == .string(patch))
        #expect(output[2]["id"]?.string?.hasPrefix("ctc_") == true)
        #expect(output[3]["id"]?.string?.hasPrefix("fc_") == true)
        #expect(encoded["usage"] == OpenAIResponsesCodec.encodeUsage(response.usage))
        #expect(encoded["usage"]?["input_tokens"] == .integer(100))
        #expect(encoded["usage"]?["total_tokens"] == .integer(105))

        let back = try OpenAIResponsesCodec.decodeRequest(.fields(["model": .string("m"), "input": .array([output[0]])]))
        #expect(back.messages.first?.parts == [.thinking(text: "t", signature: "sig", origin: .anthropicMessages)])
    }

    @Test("a response cut short by the limit is incomplete")
    func incomplete() {
        let response = GatewayCanonicalResponse(id: "resp_x", model: "m", parts: [.text("cut")], stop: .maxTokens, usage: GatewayUsage())
        let encoded = OpenAIResponsesCodec.encodeResponse(response, request: GatewayCanonicalRequest(model: "m"))
        #expect(encoded["status"] == .string("incomplete"))
        #expect(encoded["incomplete_details"] == .fields(["reason": .string("max_output_tokens")]))
    }

    @Test("errors decode from the OpenAI shape and fall back to the truncated raw body")
    func errors() {
        let parsed = OpenAIResponsesCodec.decodeError(
            status: 429,
            body: Data(#"{"error":{"message":"Slow down","type":"rate_limit_error","code":"rate_limit_exceeded"}}"#.utf8)
        )
        #expect(parsed == GatewayUpstreamError(status: 429, kind: "rate_limit_error", message: "Slow down"))
        let raw = OpenAIResponsesCodec.decodeError(status: 502, body: Data(String(repeating: "x", count: 3_000).utf8))
        #expect(raw.kind == "server_error")
        #expect(raw.message.count == 2_000)
    }

    @Test("an error encodes with a type taken from the kind or mapped from the status", arguments: [
        (400, "", "invalid_request_error"), (401, "", "authentication_error"), (402, "", "insufficient_quota"),
        (403, "", "permission_error"), (404, "", "not_found_error"), (429, "", "rate_limit_error"),
        (503, "", "server_error"), (400, "context_length_exceeded", "context_length_exceeded"),
    ])
    func encodeError(status: Int, kind: String, type: String) {
        let encoded = OpenAIResponsesCodec.encodeError(GatewayUpstreamError(status: status, kind: kind, message: "m"))
        #expect(encoded["error"]?["type"] == .string(type))
        #expect(encoded["error"]?["message"] == .string("m"))
        #expect(encoded["error"]?["param"] == .null)
    }
}

@Suite("OpenAI Responses stream codec", .tags(.agentProtocol))
struct GatewayOpenAIResponsesStreamTests {
    private let customRequest = GatewayCanonicalRequest(model: "gpt-5", tools: [
        GatewayTool(name: "apply_patch", schema: GatewayTool.customInputSchema, kind: .custom),
        GatewayTool(name: "ls", schema: .fields(["type": .string("object")])),
    ])

    @Test("a realistic upstream stream decodes to canonical events")
    func decoder() {
        let customInput = GatewayJSON.string(patch).text
        let lines = [
            #"{"type":"response.created","sequence_number":0,"response":{"id":"resp_9","model":"gpt-5","status":"in_progress","output":[]}}"#,
            #"{"type":"response.in_progress","sequence_number":1,"response":{"id":"resp_9"}}"#,
            #"{"type":"response.output_item.added","output_index":0,"item":{"type":"reasoning","id":"rs_1","summary":[]}}"#,
            #"{"type":"response.reasoning_summary_part.added","item_id":"rs_1","output_index":0,"summary_index":0,"part":{"type":"summary_text","text":""}}"#,
            #"{"type":"response.reasoning_summary_text.delta","item_id":"rs_1","output_index":0,"summary_index":0,"delta":"Think"}"#,
            #"{"type":"response.reasoning_summary_text.delta","item_id":"rs_1","output_index":0,"summary_index":0,"delta":"ing"}"#,
            #"{"type":"response.reasoning_summary_part.added","item_id":"rs_1","output_index":0,"summary_index":1,"part":{"type":"summary_text","text":""}}"#,
            #"{"type":"response.reasoning_summary_text.delta","item_id":"rs_1","output_index":0,"summary_index":1,"delta":"more"}"#,
            #"{"type":"response.output_item.done","output_index":0,"item":{"type":"reasoning","id":"rs_1","summary":[{"type":"summary_text","text":"Thinking"},{"type":"summary_text","text":"more"}],"encrypted_content":"ENC"}}"#,
            #"{"type":"response.output_item.added","output_index":1,"item":{"type":"message","id":"msg_1","role":"assistant","content":[]}}"#,
            #"{"type":"response.output_text.delta","item_id":"msg_1","output_index":1,"content_index":0,"delta":"Hel"}"#,
            #"{"type":"response.output_text.delta","item_id":"msg_1","content_index":0,"delta":"lo"}"#,
            #"{"type":"response.output_item.done","output_index":1,"item":{"type":"message","id":"msg_1","content":[{"type":"output_text","text":"Hello"}]}}"#,
            #"{"type":"response.output_item.added","output_index":2,"item":{"type":"function_call","id":"fc_1","call_id":"call_a","name":"ls","arguments":""}}"#,
            #"{"type":"response.output_item.added","output_index":3,"item":{"type":"function_call","id":"fc_2","call_id":"call_b","name":"cat","arguments":""}}"#,
            #"{"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":2,"delta":"{\"pa"}"#,
            #"{"type":"response.function_call_arguments.delta","item_id":"fc_2","output_index":3,"delta":"{\"f\":"}"#,
            #"{"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":2,"delta":"th\":\".\"}"}"#,
            #"{"type":"response.function_call_arguments.delta","item_id":"fc_2","output_index":3,"delta":"1}"}"#,
            #"{"type":"response.function_call_arguments.done","item_id":"fc_1","output_index":2,"arguments":"{\"path\":\".\"}"}"#,
            #"{"type":"response.output_item.done","output_index":2,"item":{"type":"function_call","id":"fc_1","call_id":"call_a","name":"ls","arguments":"{\"path\":\".\"}"}}"#,
            "not json at all",
            #"{"type":"response.some_future_event","output_index":9}"#,
            #"{"type":"response.output_item.added","output_index":4,"item":{"type":"custom_tool_call","id":"ctc_1","call_id":"call_p","name":"apply_patch","input":""}}"#,
            #"{"type":"response.custom_tool_call_input.delta","item_id":"ctc_1","output_index":4,"delta":"*** Begin"}"#,
            #"{"type":"response.custom_tool_call_input.done","item_id":"ctc_1","output_index":4,"input":"# + customInput + "}",
            #"{"type":"response.output_item.done","output_index":4,"item":{"type":"custom_tool_call","id":"ctc_1","call_id":"call_p","name":"apply_patch","input":"# + customInput + "}}",
            #"{"type":"response.completed","response":{"id":"resp_9","status":"completed","usage":{"input_tokens":300,"input_tokens_details":{"cached_tokens":100},"output_tokens":40,"output_tokens_details":{"reasoning_tokens":12},"total_tokens":340}}}"#,
        ]
        var decoder = OpenAIResponsesCodec.makeStreamDecoder()
        var events: [GatewayStreamEvent] = []
        for line in lines { events += decoder.decode(event(line)) }
        events += decoder.finish()
        #expect(events == [
            .start(id: "resp_9", model: "gpt-5"),
            .thinkingDelta("Think"),
            .thinkingDelta("ing"),
            .thinkingDelta("\n\n"),
            .thinkingDelta("more"),
            .thinkingSignature("ENC"),
            .textDelta("Hel"),
            .textDelta("lo"),
            .toolCallStart(index: 0, id: "call_a", name: "ls"),
            .toolCallStart(index: 1, id: "call_b", name: "cat"),
            .toolCallDelta(index: 0, arguments: #"{"pa"#),
            .toolCallDelta(index: 1, arguments: #"{"f":"#),
            .toolCallDelta(index: 0, arguments: #"th":"."}"#),
            .toolCallDelta(index: 1, arguments: "1}"),
            .toolCallStart(index: 2, id: "call_p", name: "apply_patch"),
            .toolCallDelta(index: 2, arguments: GatewayTool.customArguments(patch)),
            .usage(GatewayUsage(freshInput: 200, cacheRead: 100, output: 40, reasoning: 12)),
            .finish(.toolUse),
        ])
    }

    @Test("a function call that arrives complete with no deltas still carries its arguments")
    func completeCall() {
        var decoder = OpenAIResponsesStreamDecoder()
        let done = #"{"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","call_id":"c","name":"f","arguments":"{\"a\":1}"}}"#
        let events = decoder.decode(event(done))
        guard case .start = events.first else {
            Issue.record("expected the stream to start first")
            return
        }
        #expect(Array(events.dropFirst()) == [
            .toolCallStart(index: 0, id: "c", name: "f"),
            .toolCallDelta(index: 0, arguments: #"{"a":1}"#),
        ])
    }

    @Test("upstream failures and error events become failures")
    func decoderFailures() {
        var decoder = OpenAIResponsesStreamDecoder()
        let failed = decoder.decode(event(#"{"type":"response.failed","response":{"status":"failed","error":{"code":"rate_limit_exceeded","message":"Too many"}}}"#))
        #expect(failed == [.failure(status: 429, kind: "rate_limit_exceeded", message: "Too many")])
        let error = decoder.decode(event(#"{"type":"error","code":"server_error","message":"Boom"}"#))
        #expect(error == [.failure(status: 500, kind: "server_error", message: "Boom")])
        let incomplete = decoder.decode(event(#"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"}}}"#))
        #expect(incomplete.last == .finish(.maxTokens))
        #expect(decoder.decode(ServerSentEvent(event: "response.output_text.delta", data: "{broken")).isEmpty)
    }

    private func source() -> GatewayCanonicalResponse {
        GatewayCanonicalResponse(
            id: "resp_round",
            model: "gpt-5",
            parts: [
                .thinking(text: "Plan it", signature: "ENC-1", origin: .openAIResponses),
                .text("Here goes"),
                .toolCall(id: "call_1", name: "ls", arguments: #"{"path":"."}"#),
                .toolCall(id: "call_2", name: "apply_patch", arguments: GatewayTool.customArguments(patch), kind: .custom),
                .toolCall(id: "call_3", name: "ls", arguments: "{}"),
            ],
            stop: .toolUse,
            usage: GatewayUsage(freshInput: 70, cacheRead: 30, output: 25, reasoning: 9)
        )
    }

    private func encode(_ events: [GatewayStreamEvent], request: GatewayCanonicalRequest) -> [GatewayJSON] {
        var encoder = OpenAIResponsesCodec.makeStreamEncoder(request: request)
        var out: [ServerSentEvent] = []
        for item in events { out += encoder.encode(item) }
        out += encoder.finish()
        return out.compactMap { sent in
            let json = GatewayJSON.parse(sent.data)
            return json?["type"]?.string == sent.event ? json : nil
        }
    }

    @Test("the encoder numbers events from 0, closes every item it opens and ends with every item and usage")
    func encoderShape() throws {
        let response = source()
        let events = encode(GatewayResponseAssembler.events(for: response), request: customRequest)
        #expect(events.compactMap { $0["sequence_number"]?.int } == Array(0 ..< events.count))
        #expect(events.first?["type"] == .string("response.created"))
        #expect(events.dropFirst().first?["type"] == .string("response.in_progress"))
        #expect(events.first?["response"]?["id"] == .string("resp_round"))

        let added = events.filter { $0["type"]?.string == "response.output_item.added" }
        let done = events.filter { $0["type"]?.string == "response.output_item.done" }
        #expect(added.count == 5)
        #expect(added.map { $0["output_index"] } == done.map { $0["output_index"] })
        #expect(added.map { $0["item"]?["id"] } == done.map { $0["item"]?["id"] })

        let completed = try #require(events.last)
        #expect(completed["type"] == .string("response.completed"))
        let output = try #require(completed["response"]?["output"]?.items)
        #expect(output == done.compactMap { $0["item"] })
        #expect(output.map { $0["type"]?.string } == ["reasoning", "message", "function_call", "custom_tool_call", "function_call"])
        #expect(output[0]["encrypted_content"] == .string("ENC-1"))
        #expect(output[0]["summary"] == .array([.fields(["type": .string("summary_text"), "text": .string("Plan it")])]))
        #expect(output[1]["content"] == .array([OpenAIResponsesCodec.outputTextPart("Here goes")]))
        #expect(output[2]["arguments"] == .string(#"{"path":"."}"#))
        #expect(output[3]["input"] == .string(patch))
        #expect(output.allSatisfy { $0["type"]?.string == "reasoning" || $0["status"] == .string("completed") })
        #expect(completed["response"]?["usage"] == OpenAIResponsesCodec.encodeUsage(response.usage))
        #expect(completed["response"]?["status"] == .string("completed"))
    }

    @Test("the encoded stream decoded and assembled again equals the source response")
    func roundTrip() {
        let response = source()
        let encoded = encode(GatewayResponseAssembler.events(for: response), request: customRequest)
        var decoder = OpenAIResponsesCodec.makeStreamDecoder()
        var assembler = GatewayResponseAssembler(origin: .openAIResponses, customTools: customRequest.customToolNames)
        for json in encoded {
            for item in decoder.decode(ServerSentEvent(event: json["type"]?.string, data: json.text)) { assembler.add(item) }
        }
        for item in decoder.finish() { assembler.add(item) }
        let assembled = assembler.response()
        #expect(assembled == response)
        #expect(assembler.failure == nil)
    }

    @Test("foreign reasoning leaves the encoder tagged with its origin")
    func foreignOrigin() throws {
        var encoder = OpenAIResponsesCodec.makeStreamEncoder(request: customRequest, origin: .anthropicMessages)
        var out = encoder.encode(.start(id: "msg_1", model: "claude"))
        out += encoder.encode(.thinkingDelta("hm"))
        out += encoder.encode(.thinkingSignature("SIG"))
        out += encoder.encode(.textDelta("ok"))
        out += encoder.finish()
        let done = try #require(out.compactMap { GatewayJSON.parse($0.data) }.first { $0["type"]?.string == "response.output_item.done" })
        #expect(done["item"]?["encrypted_content"] == .string(GatewaySignature.wrap("SIG", origin: .anthropicMessages, for: .openAIResponses)))
        #expect(GatewayJSON.parse(out[0].data)?["response"]?["id"] == .string("resp_msg_1"))
    }

    @Test("a stream stopped by the token limit ends as response.incomplete")
    func maxTokens() throws {
        let events = encode([.start(id: "resp_1", model: "m"), .textDelta("cut"), .finish(.maxTokens)], request: customRequest)
        let last = try #require(events.last)
        #expect(last["type"] == .string("response.incomplete"))
        #expect(last["response"]?["incomplete_details"]?["reason"] == .string("max_output_tokens"))
        #expect(last["response"]?["status"] == .string("incomplete"))
    }

    @Test("a failure ends the stream with response.failed and nothing after it")
    func failure() throws {
        var encoder = OpenAIResponsesCodec.makeStreamEncoder(request: customRequest)
        var out = encoder.encode(.start(id: "resp_1", model: "m"))
        out += encoder.encode(.textDelta("par"))
        out += encoder.encode(.failure(status: 529, kind: "overloaded_error", message: "Overloaded"))
        let after = encoder.encode(.textDelta("more"))
        let finished = encoder.finish()
        #expect(after.isEmpty)
        #expect(finished.isEmpty)
        let last = try #require(out.last.flatMap { GatewayJSON.parse($0.data) })
        #expect(last["type"] == .string("response.failed"))
        #expect(last["response"]?["status"] == .string("failed"))
        #expect(last["response"]?["error"] == .fields(["code": .string("overloaded_error"), "message": .string("Overloaded")]))
    }

    @Test("an encoder driven without a start still opens the response first")
    func lazyStart() {
        let events = encode([.textDelta("x"), .finish(.endTurn)], request: customRequest)
        #expect(events.prefix(2).map { $0["type"]?.string } == ["response.created", "response.in_progress"])
        #expect(events.last?["response"]?["id"]?.string?.hasPrefix("resp_") == true)
    }
}
