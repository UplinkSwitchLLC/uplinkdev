import Foundation
import Testing
@testable import Core

@Suite("OpenAIChatCodec requests", .tags(.agentProtocol))
struct GatewayOpenAIChatCodecRequestTests {
    private func decode(_ text: String) throws -> GatewayCanonicalRequest {
        let body = try #require(GatewayJSON.parse(text))
        return try OpenAIChatCodec.decodeRequest(body)
    }

    @Test("system and developer messages before the conversation become the system prompt")
    func leadingSystem() throws {
        let request = try decode("""
        {"model":"m","messages":[
          {"role":"system","content":"be brief"},
          {"role":"developer","content":[{"type":"text","text":"be kind"}]},
          {"role":"user","content":"hi"},
          {"role":"developer","content":"later"}
        ]}
        """)
        #expect(request.system == [.text("be brief"), .text("be kind")])
        #expect(request.messages == [
            GatewayMessage(role: .user, parts: [.text("hi")]),
            GatewayMessage(role: .system, parts: [.text("later")]),
        ])
        #expect(request.notes.isEmpty)
    }

    @Test("array user content keeps text, a data URL image and a plain URL image in order")
    func userParts() throws {
        let request = try decode("""
        {"model":"m","messages":[{"role":"user","content":[
          {"type":"text","text":"look"},
          {"type":"image_url","image_url":{"url":"data:image/png;base64,AAAA","detail":"high"}},
          {"type":"image_url","image_url":{"url":"https://example.com/a.jpg"}},
          {"type":"input_audio","input_audio":{"data":"x","format":"wav"}}
        ]}]}
        """)
        #expect(request.messages[0].parts == [
            .text("look"),
            .image(.base64(mediaType: "image/png", data: "AAAA")),
            .image(.url("https://example.com/a.jpg")),
        ])
        #expect(request.notes == ["left out a content part of type input_audio"])
    }

    @Test("an assistant message keeps reasoning, text and parallel tool calls with arguments verbatim")
    func assistantMessage() throws {
        let request = try decode("""
        {"model":"m","messages":[
          {"role":"user","content":"go"},
          {"role":"assistant","content":null,"reasoning_content":"plan","tool_calls":[
            {"id":"a","type":"function","function":{"name":"read","arguments":"{\\"path\\": \\"x\\"}"}},
            {"id":"b","type":"function","function":{"name":"list","arguments":""}}
          ]}
        ]}
        """)
        #expect(request.messages[1] == GatewayMessage(role: .assistant, parts: [
            .thinking(text: "plan", signature: nil, origin: .openAIChat),
            .toolCall(id: "a", name: "read", arguments: "{\"path\": \"x\"}"),
            .toolCall(id: "b", name: "list", arguments: ""),
        ]))
    }

    @Test("a wrapped reasoning signature comes back with its signature and origin")
    func reasoningSignature() throws {
        let wrapped = GatewaySignature.wrap("sig", origin: .anthropicMessages, for: .openAIChat)
        let request = try decode("""
        {"model":"m","messages":[{"role":"user","content":"q"},
          {"role":"assistant","content":"a","reasoning":"why","reasoning_signature":"\(wrapped)"}]}
        """)
        #expect(request.messages[1].parts == [
            .thinking(text: "why", signature: "sig", origin: .anthropicMessages),
            .text("a"),
        ])
    }

    @Test("consecutive tool messages collapse into one user message and a following user message stays separate")
    func toolCollapse() throws {
        let request = try decode("""
        {"model":"m","messages":[
          {"role":"user","content":"go"},
          {"role":"assistant","tool_calls":[{"id":"a","type":"function","function":{"name":"f","arguments":"{}"}},
                                            {"id":"b","type":"function","function":{"name":"g","arguments":"{}"}}]},
          {"role":"tool","tool_call_id":"a","content":"one"},
          {"role":"tool","tool_call_id":"b","content":[{"type":"text","text":"two"}]},
          {"role":"user","content":"next"}
        ]}
        """)
        #expect(request.messages.count == 4)
        #expect(request.messages[2] == GatewayMessage(role: .user, parts: [
            .toolResult(id: "a", content: [.text("one")]),
            .toolResult(id: "b", content: [.text("two")]),
        ]))
        #expect(request.messages[3] == GatewayMessage(role: .user, parts: [.text("next")]))
    }

    @Test("max_tokens and max_completion_tokens both decode, the newer one winning")
    func maxTokens() throws {
        let table: [(String, Int)] = [
            (#"{"model":"m","messages":[],"max_tokens":100}"#, 100),
            (#"{"model":"m","messages":[],"max_completion_tokens":200}"#, 200),
            (#"{"model":"m","messages":[],"max_completion_tokens":300,"max_tokens":5}"#, 300),
            (#"{"model":"m","messages":[],"max_tokens":5,"max_completion_tokens":300}"#, 300),
        ]
        for (text, expected) in table {
            #expect(try decode(text).maxOutputTokens == expected)
        }
    }

    @Test("sampling, stop, stream, tool choice and both reasoning spellings decode")
    func settings() throws {
        let request = try decode("""
        {"model":"m","messages":[],"temperature":0.5,"top_p":0.9,"stop":"END","stream":true,
         "stream_options":{"include_usage":true},"parallel_tool_calls":false,
         "tool_choice":{"type":"function","function":{"name":"f"}},"reasoning_effort":"high"}
        """)
        #expect(request.temperature == 0.5)
        #expect(request.topP == 0.9)
        #expect(request.stop == ["END"])
        #expect(request.stream)
        #expect(request.parallelToolCalls == false)
        #expect(request.toolChoice == .tool("f"))
        #expect(request.reasoning?.effort == "high")
        #expect(request.notes.isEmpty)
        let routed = try decode(#"{"model":"m","messages":[],"stop":["a","b"],"tool_choice":"required","reasoning":{"effort":"low"}}"#)
        #expect(routed.stop == ["a", "b"])
        #expect(routed.toolChoice == .required)
        #expect(routed.reasoning?.effort == "low")
    }

    @Test("unknown keys produce one note, response_format and n above one get their own")
    func unknownKeys() throws {
        let request = try decode("""
        {"model":"m","messages":[],"logit_bias":{},"seed":1,"response_format":{"type":"json_object"},"n":2}
        """)
        #expect(request.notes.count == 3)
        #expect(request.notes.contains("left out: logit_bias, seed"))
        #expect(request.notes.contains { $0.contains("response_format") })
        #expect(request.notes.contains { $0.contains("n: 2") })
    }

    @Test("a body with no model or no messages is refused")
    func missing() throws {
        #expect(throws: GatewayTranslationError.missing("model")) { try decode(#"{"messages":[]}"#) }
        #expect(throws: GatewayTranslationError.missing("messages")) { try decode(#"{"model":"m"}"#) }
        #expect(throws: GatewayTranslationError.invalidJSON) { try OpenAIChatCodec.decodeRequest(.array([])) }
    }

    @Test("a tool schema keeps its key order through decode and encode")
    func schemaOrder() throws {
        let schema = #"{"type":"object","properties":{"zeta":{"type":"string"},"alpha":{"type":"integer"},"mid":{"type":"boolean"}},"required":["zeta","alpha"],"additionalProperties":false}"#
        let request = try decode("""
        {"model":"m","messages":[],"tools":[{"type":"function","function":{"name":"f","description":"d","parameters":\(schema),"strict":true}}]}
        """)
        let encoded = OpenAIChatCodec.encodeRequest(request, definition: nil).body
        let parameters = try #require(encoded["tools"]?[0]?["function"]?["parameters"])
        #expect(parameters == GatewayJSON.parse(schema))
        #expect(parameters.text == schema)
        #expect(encoded["tools"]?[0]?["function"]?["strict"] == .bool(true))
    }

    @Test("cache_control on a text part and on a tool survives decode and encode")
    func cacheControl() throws {
        let request = try decode("""
        {"model":"m","messages":[
          {"role":"system","content":[{"type":"text","text":"long","cache_control":{"type":"ephemeral","ttl":"1h"}}]},
          {"role":"user","content":[{"type":"text","text":"q","cache_control":{"type":"ephemeral"}}]}
        ],"tools":[{"type":"function","function":{"name":"f","parameters":{}},"cache_control":{"type":"ephemeral"}}]}
        """)
        let ephemeral = GatewayJSON.fields(["type": .string("ephemeral")])
        #expect(request.system == [.text("long", cache: .fields(["type": .string("ephemeral"), "ttl": .string("1h")]))])
        #expect(request.messages[0].parts == [.text("q", cache: ephemeral)])
        #expect(request.tools[0].cache == ephemeral)
        let body = OpenAIChatCodec.encodeRequest(request, definition: nil).body
        #expect(body["messages"]?[0]?["content"]?[0]?["cache_control"]?["ttl"] == .string("1h"))
        #expect(body["messages"]?[1]?["content"]?[0]?["cache_control"] == ephemeral)
        #expect(body["tools"]?[0]?["cache_control"] == ephemeral)
    }
}

@Suite("OpenAIChatCodec request encoding", .tags(.agentProtocol))
struct GatewayOpenAIChatCodecEncodeTests {
    private let reasoningModel = GatewayModelDefinition(model: "r", supportsReasoning: true)
    private let plainModel = GatewayModelDefinition(model: "p", supportsReasoning: false)

    @Test("a canonical tool result message splits into tool messages and a trailing user message")
    func toolResults() {
        let request = GatewayCanonicalRequest(model: "m", messages: [
            GatewayMessage(role: .user, parts: [
                .toolResult(id: "a", content: [.text("one"), .text("more")]),
                .toolResult(id: "b", content: [.text("shot"), .image(.base64(mediaType: "image/png", data: "QQ"))]),
                .text("and now"),
            ]),
        ])
        let encoded = OpenAIChatCodec.encodeRequest(request, definition: nil)
        let messages = encoded.body["messages"]?.items ?? []
        #expect(messages.count == 3)
        #expect(messages[0] == .fields(["role": .string("tool"), "tool_call_id": .string("a"), "content": .string("one\nmore")]))
        #expect(messages[1] == .fields(["role": .string("tool"), "tool_call_id": .string("b"), "content": .string("shot")]))
        #expect(messages[2]["role"] == .string("user"))
        #expect(messages[2]["content"]?[0]?["image_url"]?["url"] == .string("data:image/png;base64,QQ"))
        #expect(messages[2]["content"]?[1]?["text"] == .string("and now"))
        #expect(encoded.notes.count == 1)
    }

    @Test("a cache breakpoint on a tool result survives as text parts, and a result without one stays a plain string")
    func toolResultCacheBreakpoint() {
        let ephemeral = GatewayJSON.fields(["type": .string("ephemeral")])
        let request = GatewayCanonicalRequest(model: "m", messages: [
            GatewayMessage(role: .user, parts: [
                .toolResult(id: "a", content: [.text("plain")]),
                .toolResult(id: "b", content: [.text("head"), .text("tail")], cache: ephemeral),
                .toolResult(id: "c", content: [], cache: ephemeral),
            ]),
        ])
        let encoded = OpenAIChatCodec.encodeRequest(request, definition: nil)
        let messages = encoded.body["messages"]?.items ?? []
        #expect(messages[0]["content"] == .string("plain"))
        #expect(messages[1]["content"] == .array([
            .fields(["type": .string("text"), "text": .string("head")]),
            .fields(["type": .string("text"), "text": .string("tail"), "cache_control": ephemeral]),
        ]))
        #expect(messages[2]["content"] == .string(""))
        #expect(encoded.notes == ["left out a cache breakpoint on an empty tool result"])
    }

    @Test("a single plain text user part is sent as a string, anything else as an array")
    func userShapes() {
        let request = GatewayCanonicalRequest(model: "m", system: [.text("a"), .text("b")], messages: [
            GatewayMessage(role: .user, parts: [.text("hello")]),
            GatewayMessage(role: .user, parts: [.text("see"), .image(.url("https://x/y.png"))]),
        ])
        let messages = OpenAIChatCodec.encodeRequest(request, definition: nil).body["messages"]?.items ?? []
        #expect(messages[0] == .fields(["role": .string("system"), "content": .string("a\n\nb")]))
        #expect(messages[1]["content"] == .string("hello"))
        #expect(messages[2]["content"]?.items?.count == 2)
        #expect(messages[2]["content"]?[1]?["image_url"]?["url"] == .string("https://x/y.png"))
    }

    @Test("an assistant message sends tool calls with arguments verbatim and null content")
    func assistantCalls() {
        let request = GatewayCanonicalRequest(model: "m", messages: [
            GatewayMessage(role: .assistant, parts: [
                .toolCall(id: "a", name: "f", arguments: "{\"x\": 1}"),
                .toolCall(id: "b", name: "patch", arguments: "", kind: .custom),
            ]),
        ], tools: [GatewayTool(name: "patch", schema: .object([]), kind: .custom)])
        let body = OpenAIChatCodec.encodeRequest(request, definition: nil).body
        let message = body["messages"]?[0]
        #expect(message?["content"] == .null)
        #expect(message?["tool_calls"]?[0]?["function"]?["arguments"] == .string("{\"x\": 1}"))
        #expect(message?["tool_calls"]?[1]?["function"]?["arguments"] == .string("{}"))
        #expect(message?["tool_calls"]?[1]?["type"] == .string("function"))
        #expect(body["tools"]?[0]?["function"]?["parameters"] == GatewayTool.customInputSchema)
    }

    @Test("reasoning_content and reasoning_effort follow supportsReasoning")
    func reasoningGate() {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [GatewayMessage(role: .assistant, parts: [
                .thinking(text: "hm", signature: "s", origin: .anthropicMessages),
                .text("done"),
            ])],
            reasoning: GatewayReasoning(budgetTokens: 10_000)
        )
        let table: [(GatewayModelDefinition?, Bool, String?, Int)] = [
            (reasoningModel, true, "medium", 0),
            (plainModel, false, nil, 2),
            (nil, false, "medium", 1),
        ]
        for (definition, sendsThinking, effort, noteCount) in table {
            let encoded = OpenAIChatCodec.encodeRequest(request, definition: definition)
            #expect((encoded.body["messages"]?[0]?["reasoning_content"] == .string("hm")) == sendsThinking)
            #expect(encoded.body["reasoning_effort"]?.string == effort)
            #expect(encoded.notes.count == noteCount)
        }
    }

    @Test("stream_options.include_usage is added only when streaming")
    func streamOptions() {
        var request = GatewayCanonicalRequest(model: "m", maxOutputTokens: 50, stop: ["x"])
        let quiet = OpenAIChatCodec.encodeRequest(request, definition: nil).body
        #expect(quiet["stream"] == nil)
        #expect(quiet["stream_options"] == nil)
        #expect(quiet["max_completion_tokens"] == .integer(50))
        #expect(quiet["stop"] == .array([.string("x")]))
        request.stream = true
        let streaming = OpenAIChatCodec.encodeRequest(request, definition: nil).body
        #expect(streaming["stream"] == .bool(true))
        #expect(streaming["stream_options"] == .fields(["include_usage": .bool(true)]))
    }

    @Test("tool choice encodes in every shape")
    func toolChoice() {
        let table: [(GatewayToolChoice, GatewayJSON)] = [
            (.automatic, .string("auto")),
            (.none, .string("none")),
            (.required, .string("required")),
            (.tool("f"), .fields(["type": .string("function"), "function": .fields(["name": .string("f")])])),
        ]
        for (choice, expected) in table {
            let request = GatewayCanonicalRequest(model: "m", toolChoice: choice)
            #expect(OpenAIChatCodec.encodeRequest(request, definition: nil).body["tool_choice"] == expected)
        }
    }
}

@Suite("OpenAIChatCodec responses and errors", .tags(.agentProtocol))
struct GatewayOpenAIChatCodecResponseTests {
    @Test("cached tokens in three provider spellings give the right fresh and cached split")
    func cachedUsage() throws {
        let table: [(String, GatewayUsage)] = [
            (#"{"prompt_tokens":100,"completion_tokens":20,"prompt_tokens_details":{"cached_tokens":60},"completion_tokens_details":{"reasoning_tokens":5}}"#,
             GatewayUsage(freshInput: 40, cacheRead: 60, output: 20, reasoning: 5)),
            (#"{"prompt_tokens":100,"completion_tokens":20,"prompt_cache_hit_tokens":70,"prompt_cache_miss_tokens":30}"#,
             GatewayUsage(freshInput: 30, cacheRead: 70, output: 20)),
            (#"{"prompt_tokens":100,"completion_tokens":20,"cache_read_input_tokens":50,"cache_creation_input_tokens":30}"#,
             GatewayUsage(freshInput: 20, cacheRead: 50, cacheWrite: 30, output: 20)),
            (#"{"prompt_tokens":10,"completion_tokens":1,"cache_read_input_tokens":50}"#,
             GatewayUsage(freshInput: 0, cacheRead: 50, output: 1)),
        ]
        for (usage, expected) in table {
            let body = try #require(GatewayJSON.parse(#"{"id":"c","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"hi"},"finish_reason":"stop"}],"usage":"# + usage + "}"))
            #expect(try OpenAIChatCodec.decodeResponse(body).usage == expected)
        }
    }

    @Test("a response decodes reasoning, text, tool calls and the finish reason")
    func decodeResponse() throws {
        let body = try #require(GatewayJSON.parse("""
        {"id":"chatcmpl-1","object":"chat.completion","model":"gpt","choices":[{"index":0,"message":{"role":"assistant",
          "content":"ok","reasoning_content":"think","tool_calls":[{"id":"c1","type":"function","function":{"name":"f","arguments":"{\\"a\\":1}"}}]},
          "finish_reason":"tool_calls"}]}
        """))
        let response = try OpenAIChatCodec.decodeResponse(body)
        #expect(response.id == "chatcmpl-1")
        #expect(response.model == "gpt")
        #expect(response.parts == [
            .thinking(text: "think", signature: nil, origin: .openAIChat),
            .text("ok"),
            .toolCall(id: "c1", name: "f", arguments: "{\"a\":1}"),
        ])
        #expect(response.stop == .toolUse)
    }

    @Test("finish reasons map both ways")
    func finishReasons() {
        let table: [(String, GatewayStopReason)] = [
            ("stop", .endTurn), ("length", .maxTokens), ("tool_calls", .toolUse), ("content_filter", .refusal), ("odd", .other("odd")),
        ]
        for (raw, stop) in table {
            #expect(OpenAIChatCodec.stopReason(raw) == stop)
            #expect(OpenAIChatCodec.finishReason(stop) == raw)
        }
        #expect(OpenAIChatCodec.stopReason("function_call") == .toolUse)
    }

    @Test("a response encodes in the Chat Completions shape with a wrapped foreign signature")
    func encodeResponse() {
        let response = GatewayCanonicalResponse(
            id: "r1",
            model: "claude",
            parts: [
                .thinking(text: "hmm", signature: "sig", origin: .anthropicMessages),
                .text("hello"),
                .toolCall(id: "t", name: "f", arguments: "{}"),
            ],
            stop: .toolUse,
            usage: GatewayUsage(freshInput: 10, cacheRead: 30, cacheWrite: 5, output: 7, reasoning: 2)
        )
        let body = OpenAIChatCodec.encodeResponse(response, request: GatewayCanonicalRequest(model: "m"))
        #expect(body["object"] == .string("chat.completion"))
        #expect(body["created"]?.int ?? 0 > 1_700_000_000)
        let message = body["choices"]?[0]?["message"]
        #expect(message?["content"] == .string("hello"))
        #expect(message?["reasoning_content"] == .string("hmm"))
        #expect(message?["reasoning_signature"] == .string(GatewaySignature.wrap("sig", origin: .anthropicMessages, for: .openAIChat)))
        #expect(message?["tool_calls"]?[0]?["id"] == .string("t"))
        #expect(body["choices"]?[0]?["finish_reason"] == .string("tool_calls"))
        let usage = body["usage"]
        #expect(usage?["prompt_tokens"] == .integer(45))
        #expect(usage?["completion_tokens"] == .integer(7))
        #expect(usage?["total_tokens"] == .integer(52))
        #expect(usage?["prompt_tokens_details"]?["cached_tokens"] == .integer(30))
        #expect(usage?["completion_tokens_details"]?["reasoning_tokens"] == .integer(2))
    }

    @Test("errors decode from every spelling and fall back to the truncated raw text")
    func decodeError() {
        let table: [(String, String, String)] = [
            (#"{"error":{"message":"bad key","type":"invalid_request_error","code":"invalid_api_key"}}"#, "bad key", "invalid_request_error"),
            (#"{"error":"plain"}"#, "plain", ""),
            (#"{"detail":"Not Found"}"#, "Not Found", ""),
            ("upstream exploded", "upstream exploded", ""),
        ]
        for (body, message, kind) in table {
            let error = OpenAIChatCodec.decodeError(status: 400, body: Data(body.utf8))
            #expect(error == GatewayUpstreamError(status: 400, kind: kind, message: message))
        }
        let long = String(repeating: "x", count: 3_000)
        #expect(OpenAIChatCodec.decodeError(status: 500, body: Data(long.utf8)).message.count == 2_000)
    }

    @Test("errors encode with the kind or a type mapped from the status")
    func encodeError() {
        let table: [(Int, String, String)] = [
            (400, "", "invalid_request_error"), (401, "", "authentication_error"), (402, "", "insufficient_quota"),
            (403, "", "permission_error"), (404, "", "not_found_error"), (429, "", "rate_limit_error"),
            (503, "", "server_error"), (400, "custom_kind", "custom_kind"),
        ]
        for (status, kind, type) in table {
            let body = OpenAIChatCodec.encodeError(GatewayUpstreamError(status: status, kind: kind, message: "m"))
            #expect(body["error"]?["type"] == .string(type))
            #expect(body["error"]?["message"] == .string("m"))
            #expect(body["error"]?["param"] == .null)
        }
    }
}

@Suite("OpenAIChatCodec streams", .tags(.agentProtocol))
struct GatewayOpenAIChatCodecStreamTests {
    private func run(_ lines: [String]) -> [GatewayStreamEvent] {
        var decoder = OpenAIChatCodec.makeStreamDecoder()
        var out: [GatewayStreamEvent] = []
        for line in lines { out += decoder.decode(ServerSentEvent(data: line)) }
        out += decoder.finish()
        return out
    }

    private func assemble(_ events: [GatewayStreamEvent]) -> GatewayCanonicalResponse {
        var assembler = GatewayResponseAssembler(origin: .openAIChat)
        for event in events { assembler.add(event) }
        return assembler.response()
    }

    private func chunk(_ delta: String, finish: String = "null") -> String {
        #"{"id":"c","object":"chat.completion.chunk","created":1,"model":"m","choices":[{"index":0,"delta":"# + delta + #","finish_reason":"# + finish + "}]}"
    }

    @Test("two parallel calls with interleaved fragments split mid-string reassemble")
    func interleavedCalls() {
        let events = run([
            chunk(#"{"role":"assistant","content":""}"#),
            chunk(#"{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"read","arguments":""}}]}"#),
            chunk(#"{"tool_calls":[{"index":1,"id":"b","type":"function","function":{"name":"list","arguments":"{\"di"}}]}"#),
            chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":"{\"pa"}}]}"#),
            chunk(#"{"tool_calls":[{"index":1,"function":{"arguments":"r\": \"/t"}}]}"#),
            chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":"th\": \"x\"}"}}]}"#),
            chunk(#"{"tool_calls":[{"index":1,"function":{"arguments":"mp\"}"}}]}"#),
            chunk("{}", finish: #""tool_calls""#),
            #"{"id":"c","object":"chat.completion.chunk","created":1,"model":"m","choices":[],"usage":{"prompt_tokens":9,"completion_tokens":4,"total_tokens":13}}"#,
            "[DONE]",
        ])
        #expect(events.first == .start(id: "c", model: "m"))
        let response = assemble(events)
        #expect(response.parts == [
            .toolCall(id: "a", name: "read", arguments: "{\"path\": \"x\"}"),
            .toolCall(id: "b", name: "list", arguments: "{\"dir\": \"/tmp\"}"),
        ])
        #expect(response.stop == .toolUse)
        #expect(response.usage == GatewayUsage(freshInput: 9, output: 4))
    }

    @Test("a whole call in one chunk, and a call whose name comes first, both reassemble")
    func callStyles() {
        let whole = run([
            chunk(#"{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"f","arguments":"{\"x\":1}"}},{"index":1,"id":"b","type":"function","function":{"name":"g","arguments":"{}"}}]}"#),
            chunk("{}", finish: #""tool_calls""#),
        ])
        #expect(assemble(whole).parts == [
            .toolCall(id: "a", name: "f", arguments: "{\"x\":1}"),
            .toolCall(id: "b", name: "g", arguments: "{}"),
        ])
        let nameFirst = run([
            chunk(#"{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"f"}}]}"#),
            chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":"{\"x\""}}]}"#),
            chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":":2}"}}]}"#),
        ])
        #expect(nameFirst.filter { if case .toolCallStart = $0 { true } else { false } }.count == 1)
        #expect(assemble(nameFirst).parts == [.toolCall(id: "a", name: "f", arguments: "{\"x\":2}")])
    }

    @Test("calls with no index are told apart by their ids")
    func missingIndex() {
        let events = run([
            chunk(#"{"tool_calls":[{"id":"a","type":"function","function":{"name":"f","arguments":"{\"q\""}}]}"#),
            chunk(#"{"tool_calls":[{"function":{"arguments":":1}"}}]}"#),
            chunk(#"{"tool_calls":[{"id":"b","type":"function","function":{"name":"g","arguments":"{}"}}]}"#),
        ])
        #expect(assemble(events).parts == [
            .toolCall(id: "a", name: "f", arguments: "{\"q\":1}"),
            .toolCall(id: "b", name: "g", arguments: "{}"),
        ])
    }

    @Test("reasoning deltas in both spellings become thinking ahead of the text")
    func reasoningDeltas() {
        let events = run([
            chunk(#"{"role":"assistant","reasoning_content":"step one, "}"#),
            chunk(#"{"reasoning":"step two"}"#),
            chunk(#"{"content":"answer"}"#),
            chunk("{}", finish: #""stop""#),
        ])
        #expect(events.contains(.thinkingDelta("step one, ")))
        let response = assemble(events)
        #expect(response.parts == [.thinking(text: "step one, step two", signature: nil, origin: .openAIChat), .text("answer")])
        #expect(response.stop == .endTurn)
    }

    @Test("an error chunk is a failure, and malformed JSON and DONE are skipped")
    func errorsAndJunk() {
        let events = run([
            "{not json",
            "[DONE]",
            #"{"error":{"message":"overloaded","type":"server_error","code":503}}"#,
        ])
        #expect(events == [.failure(status: 503, kind: "server_error", message: "overloaded")])
    }

    @Test("the encoder round trips through the decoder and assembler to the source response")
    func roundTrip() throws {
        let source = GatewayCanonicalResponse(
            id: "chatcmpl-x",
            model: "model-1",
            parts: [
                .thinking(text: "consider", signature: "opaque-sig", origin: .openAIChat),
                .text("Here you go"),
                .toolCall(id: "call_1", name: "read", arguments: "{\"path\":\"a\"}"),
                .toolCall(id: "call_2", name: "write", arguments: "{\"path\":\"b\"}"),
            ],
            stop: .toolUse,
            usage: GatewayUsage(freshInput: 12, cacheRead: 30, output: 8, reasoning: 3)
        )
        var encoder = OpenAIChatCodec.makeStreamEncoder(request: GatewayCanonicalRequest(model: "model-1"))
        var wire = Data()
        for event in GatewayResponseAssembler.events(for: source) {
            for sse in encoder.encode(event) { wire += sse.encoded }
        }
        for sse in encoder.finish() { wire += sse.encoded }
        var parser = ServerSentEventParser()
        let parsed = parser.append(wire) + parser.finish()
        #expect(parsed.last?.data == "[DONE]")
        let first = try #require(GatewayJSON.parse(parsed[0].data))
        #expect(first["choices"]?[0]?["delta"] == .fields(["role": .string("assistant"), "content": .string("")]))
        let ids = Set(parsed.dropLast().compactMap { GatewayJSON.parse($0.data)?["id"]?.string })
        #expect(ids == ["chatcmpl-x"])
        #expect(assemble(run(parsed.map(\.data))) == source)
    }

    @Test("a foreign origin signature is wrapped in the stream")
    func foreignSignature() {
        var encoder = OpenAIChatCodec.makeStreamEncoder(request: GatewayCanonicalRequest(model: "m"), origin: .anthropicMessages)
        var events: [ServerSentEvent] = []
        for event: GatewayStreamEvent in [.start(id: "i", model: "m"), .thinkingDelta("t"), .thinkingSignature("ab"), .thinkingSignature("cd")] {
            events += encoder.encode(event)
        }
        events += encoder.finish()
        let wrapped = GatewaySignature.wrap("abcd", origin: .anthropicMessages, for: .openAIChat)
        #expect(events.contains { GatewayJSON.parse($0.data)?["choices"]?[0]?["delta"]?["reasoning_signature"]?.string == wrapped })
    }

    @Test("a failure emits one error event and DONE at finish")
    func encoderFailure() {
        var encoder = OpenAIChatCodec.makeStreamEncoder(request: GatewayCanonicalRequest(model: "m"))
        let opened = encoder.encode(.start(id: "i", model: "m"))
        let failed = encoder.encode(.failure(status: 429, kind: "", message: "slow down"))
        let ignored = encoder.encode(.textDelta("late"))
        let closing = encoder.finish()
        #expect(opened.count == 1)
        #expect(failed.count == 1)
        let error = GatewayJSON.parse(failed[0].data)?["error"]
        #expect(error?["message"] == .string("slow down"))
        #expect(error?["type"] == .string("rate_limit_error"))
        #expect(error?["code"] == .integer(429))
        #expect(ignored.isEmpty)
        #expect(closing.map(\.data) == ["[DONE]"])
    }

    @Test("finish without a finish event still closes with a stop reason, usage and DONE")
    func finishWithoutFinish() {
        var encoder = OpenAIChatCodec.makeStreamEncoder(request: GatewayCanonicalRequest(model: "m"))
        let opened = encoder.encode(.textDelta("hi"))
        let closing = encoder.finish()
        let again = encoder.finish()
        #expect(opened.count == 2)
        #expect(closing.count == 3)
        #expect(GatewayJSON.parse(closing[0].data)?["choices"]?[0]?["finish_reason"] == .string("stop"))
        #expect(GatewayJSON.parse(closing[1].data)?["choices"] == .array([]))
        #expect(GatewayJSON.parse(closing[1].data)?["usage"] != nil)
        #expect(closing[2].data == "[DONE]")
        #expect(again.isEmpty)
    }
}
