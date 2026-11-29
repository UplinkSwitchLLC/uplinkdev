import Foundation
import Testing
@testable import Core

@Suite("Gateway repairs and routing, end to end over loopback", .serialized)
struct GatewayRepairServiceTests {
    private static let toolRequest = """
        {"model":"lab/qwen","stream":%STREAM%,"messages":[{"role":"user","content":"read a.txt"}],"tools":\(GatewayRepairFixtures.tools)}
        """

    private static func request(streams: Bool) -> String {
        toolRequest.replacingOccurrences(of: "%STREAM%", with: streams ? "true" : "false")
    }

    private static let hermesText = #"Reading.\n<tool_call>\n{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.txt\"}}\n</tool_call>"#

    private static func chunk(_ delta: String, finish: String = "null") -> ServerSentEvent {
        ServerSentEvent(data: #"{"id":"c1","object":"chat.completion.chunk","created":1,"model":"qwen","choices":[{"index":0,"delta":\#(delta),"finish_reason":\#(finish)}]}"#)
    }

    @Test("an Anthropic client gets a real tool_use block when a Chat model streams its call as text")
    func translatedStreamConvertsTextCall() async throws {
        let events = [
            Self.chunk(#"{"role":"assistant","content":"Reading.\n<tool_"}"#),
            Self.chunk(#"{"content":"call>\n{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.txt\"}}\n</tool_call>"}"#),
            Self.chunk("{}", finish: #""stop""#),
            ServerSentEvent(data: #"{"id":"c1","choices":[],"usage":{"prompt_tokens":10,"completion_tokens":4}}"#),
            ServerSentEvent(data: "[DONE]"),
        ]
        let upstream = try await MockUpstreamServer.start { _, _ in .events(events) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider]))
        defer { service.stop() }
        let body = """
            {"model":"lab/qwen","max_tokens":256,"stream":true,"messages":[{"role":"user","content":"read a.txt"}],\
            "tools":[{"name":"read_file","input_schema":{"type":"object","properties":{"path":{"type":"string"}}}}]}
            """

        let reply = try await GatewayTestClient.send(service, "POST", "/v1/messages", token: "udgw-owner", body: body)

        var decoder = AnthropicMessagesCodec.makeStreamDecoder()
        var assembler = GatewayResponseAssembler(origin: .anthropicMessages)
        for event in reply.events {
            for decoded in decoder.decode(event) { assembler.add(decoded) }
        }
        let answer = assembler.response()
        #expect(answer.parts.first == .text("Reading.\n"))
        guard case .toolCall(_, "read_file", let arguments, _, _)? = answer.parts.last else {
            Issue.record("no tool call: \(reply.text.prefix(800))")
            return
        }
        #expect(arguments == #"{"path":"a.txt"}"#)
        #expect(answer.stop == .toolUse)
        let record = try #require(await service.telemetry.all().first)
        #expect(record.notes.contains("turned a read_file call the model wrote as text (<tool_call>) into a real tool call"))
    }

    @Test("a same protocol answer with a call written as text is repaired, and that model's later streams are decoded")
    func sameWireLearnsTextCalls() async throws {
        let plain = #"{"id":"c1","object":"chat.completion","created":1,"model":"qwen","choices":[{"index":0,"message":{"role":"assistant","content":"\#(Self.hermesText)"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":4}}"#
        let streamed = [
            Self.chunk(#"{"role":"assistant","content":"\#(Self.hermesText)"}"#),
            Self.chunk("{}", finish: #""stop""#),
            ServerSentEvent(data: #"{"id":"c1","choices":[],"usage":{"prompt_tokens":10,"completion_tokens":4}}"#),
            ServerSentEvent(data: "[DONE]"),
        ]
        let upstream = try await MockUpstreamServer.start { _, index in index == 0 ? .json(200, plain) : .events(streamed) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider]))
        defer { service.stop() }

        let first = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: Self.request(streams: false)
        )
        let message = first.json?["choices"]?[0]?["message"]
        #expect(message?["tool_calls"]?[0]?["function"]?["name"]?.string == "read_file")
        #expect(message?["content"]?.string == "Reading.\n")
        #expect(first.json?["choices"]?[0]?["finish_reason"]?.string == "tool_calls")
        #expect(await service.routeHealth.writesToolCallsAsText("lab/qwen"))

        let second = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: Self.request(streams: true)
        )
        var decoder = OpenAIChatCodec.makeStreamDecoder()
        var assembler = GatewayResponseAssembler(origin: .openAIChat)
        for event in second.events {
            for decoded in decoder.decode(event) { assembler.add(decoded) }
        }
        #expect(assembler.response().parts.last?.isToolCall == true, "\(second.text.prefix(600))")
        let records = await service.telemetry.all()
        let notes = records.flatMap(\.notes)
        #expect(notes.contains("lab/qwen writes tool calls as text, so its later answers are decoded and repaired"))
        #expect(notes.contains("decoded and re-encoded this stream so the tool calls this model writes as text could be repaired"))
        #expect(notes.contains("added stream_options.include_usage, without which the provider reports no usage for a stream"))
        let sent = upstream.requests.last.flatMap { GatewayJSON.parse($0.body) }
        #expect(sent?["stream_options"]?["include_usage"]?.bool == true)
    }

    @Test("a request for several choices is relayed as written, since a repair would keep only the first")
    func manyChoicesAreNotRepaired() async throws {
        let plain = #"{"id":"c1","object":"chat.completion","created":1,"model":"qwen","choices":[{"index":0,"message":{"role":"assistant","content":"\#(Self.hermesText)"},"finish_reason":"stop"},{"index":1,"message":{"role":"assistant","content":"other"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":4}}"#
        let upstream = try await MockUpstreamServer.start { _, _ in .json(200, plain) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider]))
        defer { service.stop() }
        let body = Self.request(streams: false).replacingOccurrences(of: #""stream":false"#, with: #""stream":false,"n":2"#)

        let reply = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: "udgw-owner", body: body)

        #expect(reply.text == plain)
        #expect(reply.json?["choices"]?.items?.count == 2)
        let record = try #require(await service.telemetry.all().first)
        #expect(record.notes.contains(GatewayService.manyChoices(try #require(GatewayJSON.parse(body)))))
        #expect(!(await service.routeHealth.writesToolCallsAsText("lab/qwen")))
    }

    @Test("a same protocol stream cut before its finish is closed by the gateway, and missing usage is named")
    func sameWireStreamClosed() async throws {
        let events = [
            Self.chunk(#"{"role":"assistant","content":"hello"}"#),
        ]
        let upstream = try await MockUpstreamServer.start { _, _ in .events(events) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider]))
        defer { service.stop() }

        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner",
            body: #"{"model":"lab/qwen","stream":true,"messages":[{"role":"user","content":"hi"}]}"#
        )

        #expect(reply.text.hasPrefix(String(decoding: events[0].encoded, as: UTF8.self)), "the relay stays byte for byte")
        #expect(reply.events.last?.data == "[DONE]")
        #expect(GatewayJSON.parse(reply.events.dropLast().last?.data ?? "")?["choices"]?[0]?["finish_reason"]?.string == "stop")
        let record = try #require(await service.telemetry.all().first)
        #expect(record.notes.contains("the stream ended without its finish marker; the gateway added finish_reason stop and [DONE]"))
        #expect(record.notes.contains("the provider sent no token usage for this stream, so its tokens are not counted"))
    }

    @Test("a primary that asked to be left alone is tried last until then, and out of credit fails over")
    func healthOrdersRoutes() async throws {
        let limited = try await MockUpstreamServer.start { _, _ in
            .json(429, #"{"error":{"message":"slow down","type":"rate_limit_error"}}"#, headers: ["retry-after": "600"])
        }
        let broke = try await MockUpstreamServer.start { _, _ in
            .json(403, #"{"error":{"message":"error code: 1010","type":"permission_error","code":"insufficient_quota"}}"#)
        }
        let healthy = try await MockUpstreamServer.start { _, _ in .json(200, GatewayFixtures.chatAnswer) }
        defer {
            limited.stop()
            broke.stop()
            healthy.stop()
        }
        let first = GatewayFixtures.provider("first", wire: .openAIChat, base: limited.baseURL + "/v1")
        let second = GatewayFixtures.provider("second", wire: .openAIChat, base: broke.baseURL + "/v1")
        let third = GatewayFixtures.provider("third", wire: .openAIChat, base: healthy.baseURL + "/v1")
        let alias = GatewayModelAlias(
            alias: "coder",
            primary: GatewayRouteTarget(provider: first.id, model: "big"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "mid"), GatewayRouteTarget(provider: third.id, model: "small")]
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [first, second, third], aliases: [alias]))
        defer { service.stop() }

        let one = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: GatewayFixtures.chat(model: "coder", user: "one")
        )
        #expect(one.status == 200)
        #expect(one.headers["x-uplinkdev-upstream"] == "third/small")
        let firstRecord = try #require(await service.telemetry.all().first)
        #expect(firstRecord.hops.map(\.status) == [429, 403])
        #expect(firstRecord.notes.contains { $0.hasPrefix("first/big is rate limited until ") })
        #expect(firstRecord.notes.contains { $0.hasPrefix("second/mid is out of credit until ") })

        let two = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: GatewayFixtures.chat(model: "coder", user: "two")
        )
        #expect(two.status == 200)
        #expect(limited.requests.count == 1, "the rate limited route was not asked again")
        #expect(broke.requests.count == 1)
        #expect(healthy.requests.count == 2)
        let secondRecord = try #require(await service.telemetry.all().last)
        #expect(secondRecord.hops.isEmpty)
        #expect(secondRecord.notes.contains { $0.hasPrefix("first/big put after the healthy routes: rate limited until ") })
        let stats = await service.routeHealth.snapshot()
        #expect(stats["third/small"]?.successes == 2)
        #expect(stats["first/big"]?.failures(of: .rateLimited) == 1)
    }
}
