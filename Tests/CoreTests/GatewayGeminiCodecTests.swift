import Foundation
import Testing
@testable import Core

@Suite("Gemini codec requests", .tags(.agentProtocol))
struct GatewayGeminiCodecRequestTests {
    private func encode(_ request: GatewayCanonicalRequest, definition: GatewayModelDefinition? = nil) -> GatewayEncodedRequest {
        GeminiCodec.encodeRequest(request, definition: definition)
    }

    private func user(_ parts: GatewayPart...) -> GatewayMessage {
        GatewayMessage(role: .user, parts: parts)
    }

    private func assistant(_ parts: GatewayPart...) -> GatewayMessage {
        GatewayMessage(role: .assistant, parts: parts)
    }

    @Test("system text parts become systemInstruction parts, one each, and the body names no model")
    func systemInstruction() {
        let request = GatewayCanonicalRequest(
            model: "gemini-3-pro",
            system: [.text("Be brief."), .text("Answer in English.")],
            messages: [user(.text("Hi"))]
        )
        let body = encode(request).body
        #expect(body["systemInstruction"] == .fields(["parts": .array([
            .fields(["text": .string("Be brief.")]),
            .fields(["text": .string("Answer in English.")]),
        ])]))
        #expect(body["model"] == nil)
        #expect(body["contents"] == .array([.fields(["role": .string("user"), "parts": .array([.fields(["text": .string("Hi")])])])]))
    }

    @Test("roles map to user and model, a mid-conversation system message becomes user text, and same-role turns merge")
    func rolesAndMerging() {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [
                user(.text("one")),
                GatewayMessage(role: .system, parts: [.text("two")]),
                assistant(.text("three")),
                assistant(.text("four")),
                user(.text("five")),
            ]
        )
        let encoded = encode(request)
        let contents = encoded.body["contents"]?.items ?? []
        #expect(contents.map { $0["role"]?.string } == ["user", "model", "user"])
        #expect(contents[0]["parts"]?.items?.compactMap { $0["text"]?.string } == ["one", "two"])
        #expect(contents[1]["parts"]?.items?.compactMap { $0["text"]?.string } == ["three", "four"])
        #expect(encoded.notes == ["a system message inside the conversation is sent to Gemini as a user turn"])
    }

    @Test("a tool schema passes into parametersJsonSchema with its key order intact")
    func toolSchemaOrder() throws {
        let schemaText = #"{"type":"object","properties":{"zeta":{"type":"string"},"alpha":{"type":"integer","minimum":1}},"required":["zeta"],"additionalProperties":false}"#
        let schema = try #require(GatewayJSON.parse(schemaText))
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [user(.text("go"))],
            tools: [
                GatewayTool(name: "lookup", description: "Find a thing", schema: schema),
                GatewayTool(name: "apply_patch", schema: GatewayTool.customInputSchema, kind: .custom),
            ]
        )
        let declarations = try #require(encode(request).body["tools"]?[0]?["functionDeclarations"]?.items)
        #expect(declarations.count == 2)
        #expect(declarations[0]["name"]?.string == "lookup")
        #expect(declarations[0]["description"]?.string == "Find a thing")
        #expect(declarations[0]["parametersJsonSchema"]?.text == schemaText)
        #expect(declarations[1]["parametersJsonSchema"] == GatewayTool.customInputSchema)
        #expect(declarations[1]["description"] == nil)
        #expect(encode(request).body["tools"]?.items?.count == 1)
    }

    @Test("tool call arguments parse into args and a tool result finds its function name by id")
    func toolCallAndResult() throws {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [
                user(.text("weather?")),
                assistant(.toolCall(id: "call_1", name: "get_weather", arguments: #"{"city":"Paris","units":"c"}"#)),
                user(.toolResult(id: "call_1", content: [.text("18"), .text("sunny")]), .text("thanks")),
            ]
        )
        let encoded = encode(request)
        let contents = try #require(encoded.body["contents"]?.items)
        let call = try #require(contents[1]["parts"]?[0]?["functionCall"])
        #expect(call == .fields([
            "name": .string("get_weather"),
            "args": .fields(["city": .string("Paris"), "units": .string("c")]),
            "id": .string("call_1"),
        ]))
        let result = try #require(contents[2]["parts"]?[0]?["functionResponse"])
        #expect(result == .fields([
            "name": .string("get_weather"),
            "id": .string("call_1"),
            "response": .fields(["output": .string("18\nsunny")]),
        ]))
        #expect(contents[2]["parts"]?[1]?["text"]?.string == "thanks")
        #expect(encoded.notes.isEmpty)
    }

    @Test("an error result sends error, an unknown call id stands in for the name, and bad arguments become an empty object")
    func errorResultAndFallbacks() throws {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [
                assistant(.toolCall(id: "call_a", name: "run", arguments: "not json"), .toolCall(id: "call_b", name: "list", arguments: "")),
                user(
                    .toolResult(id: "call_a", content: [.text("exit 1")], isError: true),
                    .toolResult(id: "call_missing", content: [.text("?")])
                ),
            ]
        )
        let encoded = encode(request)
        let contents = try #require(encoded.body["contents"]?.items)
        #expect(contents[0]["parts"]?[0]?["functionCall"]?["args"] == .object([]))
        #expect(contents[0]["parts"]?[1]?["functionCall"]?["args"] == .object([]))
        #expect(contents[1]["parts"]?[0]?["functionResponse"]?["response"] == .fields(["error": .string("exit 1")]))
        #expect(contents[1]["parts"]?[1]?["functionResponse"]?["name"]?.string == "call_missing")
        #expect(encoded.notes == [
            "tool call arguments that are not a JSON object are sent to Gemini as {}",
            "a tool result whose call is not in the conversation is sent to Gemini under its call id",
        ])
    }

    @Test("base64, data URL and web URL images map to inlineData and fileData, and tool result images follow the response")
    func images() throws {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [
                assistant(.toolCall(id: "c", name: "shot", arguments: "{}")),
                user(
                    .toolResult(id: "c", content: [.text("taken"), .image(.base64(mediaType: "image/png", data: "QUJD"))]),
                    .image(.base64(mediaType: "image/jpeg", data: "WFla")),
                    .image(.url("data:image/webp;base64,REVG")),
                    .image(.url("https://example.com/cat.png"))
                ),
            ]
        )
        let encoded = encode(request)
        let parts = try #require(encoded.body["contents"]?[1]?["parts"]?.items)
        #expect(parts.count == 5)
        #expect(parts[0]["functionResponse"]?["response"] == .fields(["output": .string("taken")]))
        #expect(parts[1] == .fields(["inlineData": .fields(["mimeType": .string("image/png"), "data": .string("QUJD")])]))
        #expect(parts[2] == .fields(["inlineData": .fields(["mimeType": .string("image/jpeg"), "data": .string("WFla")])]))
        #expect(parts[3] == .fields(["inlineData": .fields(["mimeType": .string("image/webp"), "data": .string("REVG")])]))
        #expect(parts[4] == .fields(["fileData": .fields(["fileUri": .string("https://example.com/cat.png")])]))
        #expect(encoded.notes == ["images inside a tool result are sent to Gemini as parts after the function response"])
    }

    @Test(
        "tool choice maps to a functionCallingConfig mode",
        arguments: [
            (GatewayToolChoice.automatic, GatewayJSON.fields(["mode": .string("AUTO")])),
            (.required, .fields(["mode": .string("ANY")])),
            (.none, .fields(["mode": .string("NONE")])),
            (.tool("lookup"), .fields(["mode": .string("ANY"), "allowedFunctionNames": .array([.string("lookup")])])),
        ]
    )
    func toolChoice(choice: GatewayToolChoice, expected: GatewayJSON) {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [user(.text("go"))],
            tools: [GatewayTool(name: "lookup", schema: .fields(["type": .string("object")]))],
            toolChoice: choice
        )
        #expect(encode(request).body["toolConfig"] == .fields(["functionCallingConfig": expected]))
    }

    @Test("tool choice is not sent when there are no tools")
    func toolChoiceWithoutTools() {
        let request = GatewayCanonicalRequest(model: "m", messages: [user(.text("go"))], toolChoice: .required)
        #expect(encode(request).body["toolConfig"] == nil)
        #expect(encode(request).body["tools"] == nil)
    }

    @Test(
        "reasoning maps to a thinkingConfig",
        arguments: [
            (GatewayReasoning(budgetTokens: 2_048), GatewayJSON.fields(["includeThoughts": .bool(true), "thinkingBudget": .integer(2_048)])),
            (GatewayReasoning(effort: "high", budgetTokens: 512), .fields(["includeThoughts": .bool(true), "thinkingBudget": .integer(512)])),
            (GatewayReasoning(effort: "minimal"), .fields(["includeThoughts": .bool(true), "thinkingLevel": .string("low")])),
            (GatewayReasoning(effort: "low"), .fields(["includeThoughts": .bool(true), "thinkingLevel": .string("low")])),
            (GatewayReasoning(effort: "medium"), .fields(["includeThoughts": .bool(true), "thinkingLevel": .string("medium")])),
            (GatewayReasoning(effort: "high"), .fields(["includeThoughts": .bool(true), "thinkingLevel": .string("high")])),
            (GatewayReasoning(effort: "xhigh"), .fields(["includeThoughts": .bool(true), "thinkingLevel": .string("high")])),
            (GatewayReasoning(effort: "max"), .fields(["includeThoughts": .bool(true), "thinkingLevel": .string("high")])),
            (GatewayReasoning(), .fields(["includeThoughts": .bool(true)])),
        ]
    )
    func reasoning(reasoning: GatewayReasoning, expected: GatewayJSON) {
        let request = GatewayCanonicalRequest(model: "m", messages: [user(.text("go"))], reasoning: reasoning)
        #expect(encode(request).body["generationConfig"]?["thinkingConfig"] == expected)
        let capable = GatewayModelDefinition(model: "m", supportsReasoning: true)
        #expect(encode(request, definition: capable).body["generationConfig"]?["thinkingConfig"] == expected)
    }

    @Test("reasoning is left out with a note when the model does not support it")
    func reasoningGatedOff() {
        let request = GatewayCanonicalRequest(model: "m", messages: [user(.text("go"))], reasoning: GatewayReasoning(effort: "high"))
        let encoded = encode(request, definition: GatewayModelDefinition(model: "m", supportsReasoning: false))
        #expect(encoded.body["generationConfig"] == nil)
        #expect(encoded.notes == ["reasoning is not sent to Gemini because the model is marked as not supporting it"])
    }

    @Test("sampling settings go into generationConfig in order")
    func generationConfig() {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [user(.text("go"))],
            maxOutputTokens: 1_000,
            temperature: 0.5,
            topP: 0.9,
            stop: ["END"]
        )
        #expect(encode(request).body["generationConfig"]?.text == #"{"maxOutputTokens":1000,"temperature":0.5,"topP":0.9,"stopSequences":["END"]}"#)
    }

    @Test("a Gemini thought signature round trips from a response back onto its functionCall part")
    func signatureRoundTrip() throws {
        let response = try #require(GatewayJSON.parse(#"""
        {"candidates":[{"content":{"role":"model","parts":[
          {"text":"Let me check.","thought":true},
          {"functionCall":{"name":"lookup","args":{"q":"x"},"id":"fc_1"},"thoughtSignature":"SIG123"}
        ]},"finishReason":"STOP","index":0}],"responseId":"r1","modelVersion":"gemini-3-pro"}
        """#))
        let decoded = try GeminiCodec.decodeResponse(response)
        #expect(decoded.parts == [
            .thinking(text: "Let me check.", signature: nil, origin: .gemini),
            .thinking(text: "", signature: "SIG123", origin: .gemini),
            .toolCall(id: "fc_1", name: "lookup", arguments: #"{"q":"x"}"#),
        ])
        #expect(decoded.stop == .toolUse)
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [
                user(.text("find x")),
                GatewayMessage(role: .assistant, parts: decoded.parts),
                user(.toolResult(id: "fc_1", content: [.text("found")])),
            ]
        )
        let encoded = encode(request)
        let modelParts = try #require(encoded.body["contents"]?[1]?["parts"]?.items)
        #expect(modelParts == [.fields([
            "functionCall": .fields(["name": .string("lookup"), "args": .fields(["q": .string("x")]), "id": .string("fc_1")]),
            "thoughtSignature": .string("SIG123"),
        ])])
        #expect(encoded.notes.isEmpty)
    }

    @Test("a trailing signature with no part after it is sent on an empty text part")
    func trailingSignature() {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [assistant(.text("done"), .thinking(text: "", signature: "TAIL", origin: .gemini))]
        )
        #expect(encode(request).body["contents"]?[0]?["parts"]?[1] == .fields(["text": .string(""), "thoughtSignature": .string("TAIL")]))
    }

    @Test("thinking from another protocol is left out with one note")
    func foreignThinking() {
        let request = GatewayCanonicalRequest(
            model: "m",
            messages: [
                assistant(
                    .thinking(text: "hmm", signature: "anthropic-sig", origin: .anthropicMessages),
                    .redactedThinking(data: "xyz", origin: .anthropicMessages),
                    .text("answer")
                ),
            ]
        )
        let encoded = encode(request)
        #expect(encoded.body["contents"]?[0]?["parts"] == .array([.fields(["text": .string("answer")])]))
        #expect(encoded.notes == ["thinking from another protocol is not sent to Gemini"])
    }

    @Test("cache_control markers are left out with a single note")
    func cacheControlNote() {
        let cache = GatewayJSON.fields(["type": .string("ephemeral")])
        let request = GatewayCanonicalRequest(
            model: "m",
            system: [.text("sys", cache: cache)],
            messages: [user(.text("a", cache: cache)), assistant(.text("b")), user(.text("c", cache: cache))],
            tools: [GatewayTool(name: "t", schema: .fields(["type": .string("object")]), cache: cache)]
        )
        let encoded = encode(request)
        #expect(encoded.notes == ["cache_control markers are not sent to Gemini, which caches implicitly"])
        #expect(!encoded.body.text.contains("cache_control"))
        #expect(!encoded.body.text.contains("ephemeral"))
    }
}

@Suite("Gemini codec responses", .tags(.agentProtocol))
struct GatewayGeminiCodecResponseTests {
    @Test("a response decodes text, ids and usage with cached and thought tokens split out")
    func usage() throws {
        let body = try #require(GatewayJSON.parse(#"""
        {"candidates":[{"content":{"role":"model","parts":[{"text":"Hello"},{"text":" there"}]},"finishReason":"STOP","index":0}],
         "usageMetadata":{"promptTokenCount":1200,"cachedContentTokenCount":1000,"candidatesTokenCount":40,"thoughtsTokenCount":60,"totalTokenCount":1300},
         "modelVersion":"gemini-3-flash","responseId":"resp-9"}
        """#))
        let response = try GeminiCodec.decodeResponse(body)
        #expect(response == GatewayCanonicalResponse(
            id: "resp-9",
            model: "gemini-3-flash",
            parts: [.text("Hello"), .text(" there")],
            stop: .endTurn,
            usage: GatewayUsage(freshInput: 200, cacheRead: 1_000, output: 100, reasoning: 60)
        ))
    }

    @Test(
        "finish reasons map to canonical stop reasons",
        arguments: [
            ("STOP", GatewayStopReason.endTurn),
            ("MAX_TOKENS", .maxTokens),
            ("SAFETY", .refusal),
            ("RECITATION", .refusal),
            ("BLOCKLIST", .refusal),
            ("PROHIBITED_CONTENT", .refusal),
            ("MALFORMED_FUNCTION_CALL", .other("MALFORMED_FUNCTION_CALL")),
            ("OTHER", .other("OTHER")),
        ]
    )
    func finishReasons(raw: String, expected: GatewayStopReason) throws {
        let body = GatewayJSON.fields(["candidates": .array([.fields([
            "content": .fields(["parts": .array([.fields(["text": .string("x")])])]),
            "finishReason": .string(raw),
        ])])])
        #expect(try GeminiCodec.decodeResponse(body).stop == expected)
    }

    @Test("a missing function call id is generated and missing response ids are generated too")
    func generatedIds() throws {
        let body = try #require(GatewayJSON.parse(#"{"candidates":[{"content":{"parts":[{"functionCall":{"name":"f","args":{}}}]},"finishReason":"STOP"}]}"#))
        let response = try GeminiCodec.decodeResponse(body)
        guard case .toolCall(let id, let name, let arguments, _, _) = response.parts.first else {
            Issue.record("expected a tool call")
            return
        }
        #expect(id.hasPrefix("call_"))
        #expect(name == "f")
        #expect(arguments == "{}")
        #expect(response.id.hasPrefix("resp_"))
        #expect(response.stop == .toolUse)
    }

    @Test("a blocked prompt with no candidates throws with the reason")
    func blockedPrompt() throws {
        let body = try #require(GatewayJSON.parse(#"{"promptFeedback":{"blockReason":"SAFETY"},"usageMetadata":{"promptTokenCount":5}}"#))
        #expect(throws: GatewayTranslationError.unsupported("Gemini blocked the prompt: SAFETY.")) {
            try GeminiCodec.decodeResponse(body)
        }
    }

    @Test("an error body decodes in plain and array-wrapped forms, and anything else falls back to the raw text")
    func errors() {
        let plain = Data(#"{"error":{"code":400,"message":"API key not valid.","status":"INVALID_ARGUMENT"}}"#.utf8)
        #expect(GeminiCodec.decodeError(status: 400, body: plain) == GatewayUpstreamError(status: 400, kind: "INVALID_ARGUMENT", message: "API key not valid."))
        let wrapped = Data(#"[{"error":{"code":429,"message":"Quota exceeded.","status":"RESOURCE_EXHAUSTED"}}]"#.utf8)
        #expect(GeminiCodec.decodeError(status: 429, body: wrapped) == GatewayUpstreamError(status: 429, kind: "RESOURCE_EXHAUSTED", message: "Quota exceeded."))
        let raw = String(repeating: "x", count: 2_500)
        let fallback = GeminiCodec.decodeError(status: 502, body: Data(raw.utf8))
        #expect(fallback.status == 502)
        #expect(fallback.message.count == 2_000)
    }
}

@Suite("Gemini codec streams", .tags(.agentProtocol))
struct GatewayGeminiCodecStreamTests {
    private func run(_ payloads: [String]) -> [GatewayStreamEvent] {
        var decoder = GeminiCodec.makeStreamDecoder()
        var events: [GatewayStreamEvent] = []
        for payload in payloads {
            events += decoder.decode(ServerSentEvent(data: payload))
        }
        events += decoder.finish()
        return events
    }

    @Test("a realistic stream decodes into events that assemble into the expected response")
    func realisticStream() {
        let events = run([
            #"{"candidates":[{"content":{"role":"model","parts":[{"text":"Planning the lookups.","thought":true}]},"index":0}],"usageMetadata":{"promptTokenCount":300,"totalTokenCount":300},"modelVersion":"gemini-3-pro","responseId":"r-42"}"#,
            #"{"candidates":[{"content":{"role":"model","parts":[{"text":"I will look"}]},"index":0}],"modelVersion":"gemini-3-pro","responseId":"r-42"}"#,
            #"{"candidates":[{"content":{"role":"model","parts":[{"text":" both up."}]},"index":0}],"modelVersion":"gemini-3-pro","responseId":"r-42"}"#,
            #"{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"lookup","args":{"q":"a"},"id":"fc_a"},"thoughtSignature":"SIG"},{"functionCall":{"name":"lookup","args":{"q":"b"},"id":"fc_b"}}]},"index":0}]}"#,
            "not json at all",
            #"{"candidates":[{"content":{"role":"model","parts":[]},"finishReason":"STOP","index":0}],"usageMetadata":{"promptTokenCount":300,"cachedContentTokenCount":100,"candidatesTokenCount":25,"thoughtsTokenCount":15,"totalTokenCount":340},"someNewField":true}"#,
        ])
        let usage = GatewayUsage(freshInput: 200, cacheRead: 100, output: 40, reasoning: 15)
        #expect(events == [
            .start(id: "r-42", model: "gemini-3-pro"),
            .thinkingDelta("Planning the lookups."),
            .usage(GatewayUsage(freshInput: 300)),
            .textDelta("I will look"),
            .textDelta(" both up."),
            .thinkingSignature("SIG"),
            .toolCallStart(index: 0, id: "fc_a", name: "lookup"),
            .toolCallDelta(index: 0, arguments: #"{"q":"a"}"#),
            .toolCallStart(index: 1, id: "fc_b", name: "lookup"),
            .toolCallDelta(index: 1, arguments: #"{"q":"b"}"#),
            .usage(usage),
            .finish(.toolUse),
        ])
        var assembler = GatewayResponseAssembler(origin: .gemini)
        for event in events {
            assembler.add(event)
        }
        let response = assembler.response()
        #expect(response == GatewayCanonicalResponse(
            id: "r-42",
            model: "gemini-3-pro",
            parts: [
                .thinking(text: "Planning the lookups.", signature: nil, origin: .gemini),
                .text("I will look both up."),
                .thinking(text: "", signature: "SIG", origin: .gemini),
                .toolCall(id: "fc_a", name: "lookup", arguments: #"{"q":"a"}"#),
                .toolCall(id: "fc_b", name: "lookup", arguments: #"{"q":"b"}"#),
            ],
            stop: .toolUse,
            usage: usage
        ))
        #expect(assembler.failure == nil)
    }

    @Test("a stream ending on STOP with no tool calls finishes as endTurn")
    func plainStop() {
        let events = run([#"{"candidates":[{"content":{"parts":[{"text":"hi"}]},"finishReason":"STOP"}],"responseId":"r","modelVersion":"m"}"#])
        #expect(events == [.start(id: "r", model: "m"), .textDelta("hi"), .finish(.endTurn)])
    }

    @Test("an error event becomes a failure")
    func errorEvent() {
        let events = run([
            #"{"candidates":[{"content":{"parts":[{"text":"par"}]}}],"responseId":"r","modelVersion":"m"}"#,
            #"{"error":{"code":503,"message":"The model is overloaded.","status":"UNAVAILABLE"}}"#,
        ])
        #expect(events == [
            .start(id: "r", model: "m"),
            .textDelta("par"),
            .failure(status: 503, kind: "UNAVAILABLE", message: "The model is overloaded."),
        ])
    }

    @Test("malformed events are skipped without starting the stream")
    func malformed() {
        let events = run(["{\"candidates\":[", "", #"{"candidates":[{"content":{"parts":[{"text":"ok"}]}}],"responseId":"r","modelVersion":"m"}"#])
        #expect(events == [.start(id: "r", model: "m"), .textDelta("ok")])
    }
}
