import Foundation
import Testing
@testable import Core

@Suite("Gateway service, end to end over loopback", .tags(.agentProtocol))
struct GatewayServiceTests {
    private let cheap = GatewayModelDefinition(
        model: "local-27b", inputPrice: 2, cachedInputPrice: 0.5, outputPrice: 10
    )

    @Test("a request with no token, or a wrong one, is refused in the shape the client speaks")
    func refusesWithoutAToken() async throws {
        let service = await GatewayFixtures.service(GatewayConfiguration())
        defer { service.stop() }

        let chat = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: nil, body: "{}")
        #expect(chat.status == 401)
        #expect(chat.json?["error"]?["message"]?.string?.contains("token") == true)

        let wrong = try await GatewayTestClient.send(service, "POST", "/v1/messages", token: "udgw-nope", body: "{}")
        #expect(wrong.status == 401)
        #expect(wrong.json?["type"]?.string == "error")
        #expect(wrong.json?["error"]?["type"]?.string == "authentication_error")
    }

    @Test("the health endpoint answers without a token, so a status dot can ask")
    func healthNeedsNoToken() async throws {
        let service = await GatewayFixtures.service(GatewayConfiguration())
        defer { service.stop() }
        let reply = try await GatewayTestClient.send(service, "GET", "/health", token: nil)
        #expect(reply.status == 200)
        #expect(reply.json?["status"]?.string == "ok")
    }

    @Test("the model list names every alias and every provider model, in both list shapes")
    func listsModels() async throws {
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: "http://127.0.0.1:9", models: [cheap])
        let alias = GatewayModelAlias(alias: "fast", primary: GatewayRouteTarget(provider: provider.id, model: "local-27b"))
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider], aliases: [alias]))
        defer { service.stop() }

        let openAI = try await GatewayTestClient.send(service, "GET", "/v1/models", token: "udgw-owner")
        #expect(openAI.json?["data"]?.items?.compactMap { $0["id"]?.string } == ["fast", "lab/local-27b"])

        let anthropic = try await GatewayTestClient.send(
            service, "GET", "/v1/models", token: "udgw-owner", headers: ["anthropic-version": "2023-06-01"]
        )
        #expect(anthropic.json?["data"]?.items?.first?["type"]?.string == "model")
        #expect(anthropic.json?["first_id"]?.string == "fast")
    }

    @Test("a same protocol route forwards the body as written apart from the model, and returns the answer as written")
    func passesThroughUntouched() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in .json(200, GatewayFixtures.chatAnswer, headers: ["x-ratelimit-remaining": "41"]) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1", models: [cheap])
        let alias = GatewayModelAlias(alias: "fast", primary: GatewayRouteTarget(provider: provider.id, model: "local-27b"))
        let service = await GatewayFixtures.service(
            GatewayConfiguration(providers: [provider], aliases: [alias]),
            secrets: [GatewaySecrets.reference(for: provider.id): "sk-upstream"]
        )
        defer { service.stop() }
        let workspace = WorkspaceID("w1")

        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: service.tokens.token(for: workspace),
            body: GatewayFixtures.chatRequest
        )

        #expect(reply.status == 200)
        #expect(reply.text == GatewayFixtures.chatAnswer)
        #expect(reply.headers["x-ratelimit-remaining"] == "41")
        #expect(reply.headers["x-uplinkdev-upstream"] == "lab/local-27b")

        let sent = try #require(upstream.requests.first)
        #expect(sent.path == "/v1/chat/completions")
        #expect(sent.headers["authorization"] == "Bearer sk-upstream")
        let expected = GatewayFixtures.chatRequest.replacingOccurrences(of: #""model":"fast""#, with: #""model":"local-27b""#)
        #expect(String(decoding: sent.body, as: UTF8.self) == expected)

        let record = try #require(await service.telemetry.records(for: workspace).first)
        #expect(record.status == 200)
        #expect(record.alias == "fast")
        #expect(record.upstreamHost == "127.0.0.1")
        #expect(record.usage == GatewayUsage(freshInput: 600, cacheRead: 400, output: 500))
        #expect(record.cacheHitRate == 0.4)
        let cost = try #require(record.cost)
        #expect(abs(cost - (600 * 2 + 400 * 0.5 + 500 * 10) / 1_000_000) < 1e-12)
        #expect(record.wasTranslated == false)
    }

    @Test("an Anthropic client reaches a Chat Completions provider, and the answer comes back as a message")
    func translatesAcrossProtocols() async throws {
        let answer = """
            {"id":"chatcmpl-9","object":"chat.completion","created":1,"model":"local-27b","choices":[{"index":0,\
            "message":{"role":"assistant","content":"reading","tool_calls":[{"id":"call_1","type":"function",\
            "function":{"name":"read_file","arguments":"{\\"path\\":\\"a.txt\\"}"}}]},"finish_reason":"tool_calls"}],\
            "usage":{"prompt_tokens":30,"completion_tokens":12,"total_tokens":42}}
            """
        let upstream = try await MockUpstreamServer.start { _, _ in .json(200, answer) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider]))
        defer { service.stop() }
        let request = """
            {"model":"lab/local-27b","max_tokens":512,"system":[{"type":"text","text":"be brief",\
            "cache_control":{"type":"ephemeral"}}],"messages":[{"role":"user","content":"open a.txt"}],\
            "tools":[{"name":"read_file","description":"Read","input_schema":{"type":"object",\
            "required":["path"],"properties":{"path":{"type":"string"}}}}]}
            """

        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/messages", token: "udgw-owner", body: request,
            headers: ["anthropic-version": "2023-06-01"]
        )

        #expect(reply.status == 200)
        let message = try #require(reply.json)
        #expect(message["type"]?.string == "message")
        #expect(message["stop_reason"]?.string == "tool_use")
        let blocks = try #require(message["content"]?.items)
        #expect(blocks.first?["text"]?.string == "reading")
        #expect(blocks.last?["type"]?.string == "tool_use")
        #expect(blocks.last?["name"]?.string == "read_file")
        #expect(blocks.last?["input"]?["path"]?.string == "a.txt")
        #expect(message["usage"]?["input_tokens"]?.int == 30)

        let sent = try #require(upstream.requests.first.flatMap { GatewayJSON.parse($0.body) })
        #expect(sent["model"]?.string == "local-27b")
        #expect(sent["messages"]?.items?.first?["role"]?.string == "system")
        let schema = sent["tools"]?.items?.first?["function"]?["parameters"]
        #expect(schema?.text == #"{"type":"object","required":["path"],"properties":{"path":{"type":"string"}}}"#)
        let record = try #require(await service.telemetry.all().first)
        #expect(record.wasTranslated)
    }

    @Test("a streamed Chat Completions answer reaches an Anthropic client as message events, tool call reassembled")
    func translatesAStream() async throws {
        func chunk(_ delta: String, finish: String = "null") -> ServerSentEvent {
            ServerSentEvent(data: #"{"id":"c1","object":"chat.completion.chunk","created":1,"model":"local-27b","choices":[{"index":0,"delta":\#(delta),"finish_reason":\#(finish)}]}"#)
        }
        let events = [
            chunk(#"{"role":"assistant","content":""}"#),
            chunk(#"{"content":"Rea"}"#),
            chunk(#"{"content":"ding."}"#),
            chunk(#"{"tool_calls":[{"index":0,"id":"call_7","type":"function","function":{"name":"read_file","arguments":""}}]}"#),
            chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":"{\"pa"}}]}"#),
            chunk(#"{"tool_calls":[{"index":0,"function":{"arguments":"th\":\"a.txt\"}"}}]}"#),
            chunk("{}", finish: #""tool_calls""#),
            ServerSentEvent(data: #"{"id":"c1","object":"chat.completion.chunk","created":1,"model":"local-27b","choices":[],"usage":{"prompt_tokens":20,"completion_tokens":9,"total_tokens":29}}"#),
            ServerSentEvent(data: "[DONE]"),
        ]
        let upstream = try await MockUpstreamServer.start { _, _ in .events(events) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider]))
        defer { service.stop() }
        let request = #"{"model":"lab/local-27b","max_tokens":256,"stream":true,"messages":[{"role":"user","content":"open a.txt"}]}"#

        let reply = try await GatewayTestClient.send(service, "POST", "/v1/messages", token: "udgw-owner", body: request)

        #expect(reply.status == 200)
        #expect(reply.headers["content-type"]?.contains("text/event-stream") == true)
        var decoder = AnthropicMessagesCodec.makeStreamDecoder()
        var assembler = GatewayResponseAssembler(origin: .anthropicMessages)
        for event in reply.events {
            for decoded in decoder.decode(event) { assembler.add(decoded) }
        }
        for decoded in decoder.finish() { assembler.add(decoded) }
        let assembled = assembler.response()
        #expect(assembled.parts == [
            .text("Reading."),
            .toolCall(id: "call_7", name: "read_file", arguments: #"{"path":"a.txt"}"#),
        ])
        #expect(assembled.stop == .toolUse)
        #expect(reply.events.last?.event == "message_stop")
        #expect(upstream.requests.first.flatMap { GatewayJSON.parse($0.body) }?["stream_options"]?["include_usage"]?.bool == true)

        let record = try #require(await service.telemetry.all().first)
        #expect(record.usage.output == 9)
        #expect(record.firstTokenAfter != nil)
        #expect(record.isStreaming)
    }

    @Test("a 429 fails over to the fallback, and the conversation stays on the provider that answered")
    func stickyFailoverOnRateLimit() async throws {
        let limited = try await MockUpstreamServer.start { _, _ in
            .json(429, #"{"error":{"message":"slow down","type":"rate_limit_error"}}"#)
        }
        let healthy = try await MockUpstreamServer.start { _, _ in .json(200, GatewayFixtures.chatAnswer) }
        defer {
            limited.stop()
            healthy.stop()
        }
        let first = GatewayFixtures.provider("first", wire: .openAIChat, base: limited.baseURL + "/v1")
        let second = GatewayFixtures.provider("second", wire: .openAIChat, base: healthy.baseURL + "/v1")
        let alias = GatewayModelAlias(
            alias: "abliterated",
            primary: GatewayRouteTarget(provider: first.id, model: "big"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "local-27b")]
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [first, second], aliases: [alias]))
        defer { service.stop() }
        let token = service.tokens.token(for: WorkspaceID("w1"))

        let one = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: token, body: GatewayFixtures.chat(model: "abliterated", user: "first thread")
        )
        #expect(one.status == 200)
        #expect(one.headers["x-uplinkdev-upstream"] == "second/local-27b")
        #expect(limited.requests.count == 1)
        let record = try #require(await service.telemetry.all().first)
        #expect(record.hops.map(\.status) == [429])
        #expect(record.hops.first?.provider == first.id)
        #expect(record.provider == second.id)

        let again = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: token, body: GatewayFixtures.chat(model: "abliterated", user: "first thread")
        )
        #expect(again.status == 200)
        #expect(limited.requests.count == 1, "the pinned conversation went back to the provider that refused it")
        #expect(healthy.requests.count == 2)

        _ = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: token, body: GatewayFixtures.chat(model: "abliterated", user: "another thread")
        )
        #expect(limited.requests.count == 2, "a new conversation starts on the primary")
    }

    @Test("a refusal that is the request's own fault is returned as it is, not retried elsewhere")
    func doesNotFailOverOnABadRequest() async throws {
        let refusing = try await MockUpstreamServer.start { _, _ in
            .json(400, #"{"error":{"message":"bad tool schema","type":"invalid_request_error"}}"#)
        }
        let healthy = try await MockUpstreamServer.start { _, _ in .json(200, GatewayFixtures.chatAnswer) }
        defer {
            refusing.stop()
            healthy.stop()
        }
        let first = GatewayFixtures.provider("first", wire: .openAIChat, base: refusing.baseURL + "/v1")
        let second = GatewayFixtures.provider("second", wire: .openAIChat, base: healthy.baseURL + "/v1")
        let alias = GatewayModelAlias(
            alias: "fast", primary: GatewayRouteTarget(provider: first.id, model: "big"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "local-27b")]
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [first, second], aliases: [alias]))
        defer { service.stop() }

        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: GatewayFixtures.chat(model: "fast", user: "hi")
        )
        #expect(reply.status == 400)
        #expect(reply.json?["error"]?["message"]?.string == "bad tool schema")
        #expect(healthy.requests.isEmpty)
    }

    @Test("a fallback that could cost more than the alias allows is not tried")
    func theCostGuardSkipsADearFallback() async throws {
        let failing = try await MockUpstreamServer.start { _, _ in .json(503, #"{"error":{"message":"down"}}"#) }
        let dear = try await MockUpstreamServer.start { _, _ in .json(200, GatewayFixtures.chatAnswer) }
        defer {
            failing.stop()
            dear.stop()
        }
        let first = GatewayFixtures.provider("first", wire: .openAIChat, base: failing.baseURL + "/v1")
        let second = GatewayFixtures.provider("second", wire: .openAIChat, base: dear.baseURL + "/v1", models: [
            GatewayModelDefinition(model: "frontier", maxOutputTokens: 100_000, inputPrice: 15, outputPrice: 75),
        ])
        let alias = GatewayModelAlias(
            alias: "fast", primary: GatewayRouteTarget(provider: first.id, model: "big"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "frontier")], maxRequestCost: 0.5
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [first, second], aliases: [alias]))
        defer { service.stop() }

        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: GatewayFixtures.chat(model: "fast", user: "hi")
        )
        #expect(reply.status == 503)
        #expect(dear.requests.isEmpty)
        let record = try #require(await service.telemetry.all().first)
        #expect(record.notes.contains { $0.contains("second/frontier was not tried") })
    }

    @Test("a workspace that has spent its daily budget is stopped before the provider is called, and only that workspace")
    func theBudgetBreaksTheCircuit() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in .json(200, GatewayFixtures.chatAnswer) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1", models: [cheap])
        var configuration = GatewayConfiguration(providers: [provider])
        configuration.budget = GatewayBudgetLimits(workspaceDaily: 0.006)
        let service = await GatewayFixtures.service(configuration)
        defer { service.stop() }
        let spender = service.tokens.token(for: WorkspaceID("spender"))
        let other = service.tokens.token(for: WorkspaceID("other"))
        let body = GatewayFixtures.chat(model: "lab/local-27b", user: "hi")

        let first = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: spender, body: body)
        #expect(first.status == 200)
        let second = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: spender, body: body)
        #expect(second.status == 402)
        #expect(second.json?["error"]?["message"]?.string?.contains("daily") == true)
        #expect(upstream.requests.count == 1, "the breaker is in front of the provider")

        let neighbour = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: other, body: body)
        #expect(neighbour.status == 200)

        var global = configuration
        global.budget = GatewayBudgetLimits(globalDaily: 0.01)
        await service.apply(global)
        let third = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: other, body: body)
        #expect(third.status == 402)
        #expect(upstream.requests.count == 2)
    }

    @Test("an unknown model is answered with how models are addressed here")
    func unknownModel() async throws {
        let service = await GatewayFixtures.service(GatewayConfiguration())
        defer { service.stop() }
        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: GatewayFixtures.chat(model: "nope", user: "hi")
        )
        #expect(reply.status == 404)
        #expect(reply.json?["error"]?["message"]?.string?.contains("provider/model") == true)
    }

    @Test("an unreachable provider is a 502 that names the host, and fails over like any other outage")
    func unreachableProvider() async throws {
        let healthy = try await MockUpstreamServer.start { _, _ in .json(200, GatewayFixtures.chatAnswer) }
        defer { healthy.stop() }
        let dead = GatewayFixtures.provider("dead", wire: .openAIChat, base: "http://127.0.0.1:1/v1")
        let second = GatewayFixtures.provider("second", wire: .openAIChat, base: healthy.baseURL + "/v1")
        let alias = GatewayModelAlias(
            alias: "fast", primary: GatewayRouteTarget(provider: dead.id, model: "big"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "local-27b")]
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [dead, second], aliases: [alias]))
        defer { service.stop() }

        let direct = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: GatewayFixtures.chat(model: "dead/big", user: "hi")
        )
        #expect(direct.status == 502)
        #expect(direct.json?["error"]?["message"]?.string?.contains("127.0.0.1") == true)

        let routed = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: GatewayFixtures.chat(model: "fast", user: "hi")
        )
        #expect(routed.status == 200)
    }

    @Test("bodies are kept for the inspector only when capture is on, and the ring forgets the oldest")
    func captureIsOptInAndBounded() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in .json(200, GatewayFixtures.chatAnswer) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        var configuration = GatewayConfiguration(providers: [provider])
        let service = await GatewayFixtures.service(configuration)
        defer { service.stop() }
        let body = GatewayFixtures.chat(model: "lab/local-27b", user: "hi")

        _ = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: "udgw-owner", body: body)
        #expect(await service.telemetry.all().first?.requestBody == nil)
        #expect(await service.telemetry.all().first?.responseBody == nil)

        configuration.capturesBodies = true
        configuration.captureLimit = 2
        await service.apply(configuration)
        for _ in 0 ..< 3 {
            _ = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: "udgw-owner", body: body)
        }
        let kept = await service.telemetry.all()
        #expect(kept.count == 2)
        #expect(kept.last?.requestBody == Data(body.utf8))
        #expect(kept.last?.responseBody == Data(GatewayFixtures.chatAnswer.utf8))
    }

    @Test("a taken port falls back to the next one and says so, and stopping frees it")
    func portFallback() async throws {
        let holder = try await GatewayListener.start(preferredPort: 0) { _, responder in
            await responder.respond(GatewayHTTPResponse(status: 204))
        }
        defer { holder.stop() }
        let service = GatewayService(configuration: GatewayConfiguration(port: holder.port), secrets: .inMemory())
        await service.start()

        let status = service.status
        let port = try #require(status.port)
        #expect(port != holder.port)
        #expect(status.usedFallback)
        #expect(status.baseURL == "http://127.0.0.1:\(port)")
        #expect(status.sentence.contains("was taken"))

        service.stop()
        #expect(service.status.isRunning == false)
        await #expect(throws: (any Error).self) {
            var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/health")))
            request.timeoutInterval = 3
            _ = try await URLSession.shared.data(for: request)
        }
    }

    @Test("a gateway that is switched off does not listen")
    func disabledDoesNotListen() async {
        let service = GatewayService(configuration: GatewayConfiguration(isEnabled: false, port: 0), secrets: .inMemory())
        await service.start()
        #expect(service.status.state == .disabled)
        #expect(service.environment(for: WorkspaceID("w")) == nil)
    }

    @Test("a workspace is handed the loopback address and a token that names it")
    func workspaceEnvironment() async throws {
        let service = await GatewayFixtures.service(GatewayConfiguration())
        defer { service.stop() }
        let workspace = WorkspaceID("w1")
        let environment = try #require(service.environment(for: workspace))
        #expect(environment.claudeCode["ANTHROPIC_BASE_URL"] == service.status.baseURL)
        #expect(service.tokens.caller(for: environment.claudeCode["ANTHROPIC_AUTH_TOKEN"]) == .workspace(workspace))
        #expect(environment.openAI["OPENAI_BASE_URL"]?.hasSuffix("/v1") == true)
        service.tokens.revoke(workspace)
        #expect(service.tokens.caller(for: environment.token) == nil)
    }

    @Test("archiving a workspace ends its token, and a live one keeps its own")
    func archivedWorkspaceLosesItsToken() async throws {
        let store = try makeTestStore("gateway-archived")
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r"))
        let gone = try await store.upsert(Workspace(repoID: repo.id, name: "gone", branch: "a", path: "/tmp/r/a", baseBranch: "main"))
        let live = try await store.upsert(Workspace(repoID: repo.id, name: "live", branch: "b", path: "/tmp/r/b", baseBranch: "main"))
        let tokens = GatewayTokens()
        let goneToken = tokens.token(for: gone.id)
        let liveToken = tokens.token(for: live.id)

        try await store.update(workspaceID: gone.id) { $0.state = .archived }
        await tokens.revokeArchived(in: store)

        #expect(tokens.caller(for: goneToken) == nil)
        #expect(tokens.caller(for: liveToken) == .workspace(live.id))
    }

    @Test("counting tokens for a model that is not Anthropic's is answered with an estimate, not an error")
    func countTokensEstimate() async throws {
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: "http://127.0.0.1:9/v1")
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider]))
        defer { service.stop() }
        let body = #"{"model":"lab/local-27b","messages":[{"role":"user","content":"hello there"}]}"#
        let reply = try await GatewayTestClient.send(service, "POST", "/v1/messages/count_tokens", token: "udgw-owner", body: body)
        #expect(reply.status == 200)
        #expect((reply.json?["input_tokens"]?.int ?? 0) > 0)
    }

    @Test("health is open to GET only: any other method there needs the token like every endpoint")
    func healthIsOpenToGetOnly() async throws {
        let service = await GatewayFixtures.service(GatewayConfiguration())
        defer { service.stop() }
        let posted = try await GatewayTestClient.send(service, "POST", "/health", token: nil, body: "{}")
        #expect(posted.status == 401)
        let root = try await GatewayTestClient.send(service, "POST", "/", token: nil, body: "{}")
        #expect(root.status == 401)
    }

    @Test("requests in flight are counted against the budget, so a burst cannot all pass on the same balance")
    func holdsCloseTheBurstGap() async {
        let spend = GatewaySpend()
        let workspace = GatewayCaller.workspace(WorkspaceID("w1"))
        let limits = GatewayBudgetLimits(workspaceDaily: 1)
        let first = GatewayRequestID("r1")
        let second = GatewayRequestID("r2")
        #expect(await spend.admit(first, for: workspace, limits: limits, day: "d", holding: 0.6) == .allowed)
        #expect(await spend.admit(second, for: workspace, limits: limits, day: "d", holding: 0.6) == .allowed)
        let third = await spend.admit(GatewayRequestID("r3"), for: workspace, limits: limits, day: "d", holding: 0.6)
        #expect(third == .workspaceExhausted(spent: 1.2, limit: 1))
        #expect(await spend.heldRequests == 2)

        await spend.settle(first, cost: 0.1, to: workspace, day: "d")
        await spend.settle(second, cost: 0.1, to: workspace, day: "d")
        #expect(await spend.heldRequests == 0)
        #expect(await spend.snapshot().spent(by: "w1", on: "d") == 0.2)
        #expect(await spend.admit(GatewayRequestID("r4"), for: workspace, limits: limits, day: "d", holding: 0.6) == .allowed)
        #expect(await spend.admit(GatewayRequestID("r5"), for: .workspace(WorkspaceID("w2")), limits: limits, day: "d", holding: 5) == .allowed)
    }

    @Test("a request that ends in any way lets go of what it was holding")
    func holdsAreReleasedOnFailure() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in .json(500, #"{"error":{"message":"down"}}"#) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1", models: [cheap])
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider]))
        defer { service.stop() }
        let body = GatewayFixtures.chat(model: "lab/local-27b", user: "hi")
        _ = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: "udgw-owner", body: body)
        _ = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: "udgw-owner", body: "not json")
        _ = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: "udgw-owner", body: GatewayFixtures.chat(model: "nope", user: "hi")
        )
        #expect(await service.spend.heldRequests == 0)
    }

    @Test("starting twice at once binds one listener, not two")
    func concurrentStartsBindOnce() async throws {
        let service = GatewayService(configuration: GatewayConfiguration(port: 0), secrets: .inMemory())
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 6 { group.addTask { await service.start() } }
        }
        let port = try #require(service.status.port)
        let reply = try await GatewayTestClient.send(service, "GET", "/health", token: nil)
        #expect(reply.status == 200)
        service.stop()
        await #expect(throws: (any Error).self) {
            var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/health")))
            request.timeoutInterval = 3
            _ = try await URLSession.shared.data(for: request)
        }
    }

    @Test("an answer past the read limit stops the provider and is an error, never a truncated body")
    func collectingToALimitCancels() async throws {
        let cancelled = CancelFlag()
        let (stream, feed) = AsyncThrowingStream<Data, Error>.makeStream()
        for _ in 0 ..< 4 { feed.yield(Data(repeating: 0x61, count: 600)) }
        feed.finish()
        let response = GatewayUpstreamResponse(status: 500, headers: .init(), body: stream, cancel: { cancelled.set() })
        await #expect(throws: GatewayBodyTooLarge(limit: 1_000)) {
            _ = try await response.collected(limit: 1_000)
        }
        #expect(cancelled.isSet)
    }
}
