import Foundation
import Synchronization
import Testing
@testable import Core

@Suite("The gateway adapting to a provider's models, end to end over loopback", .tags(.agentProtocol))
struct GatewayAdaptiveServiceTests {
    private static let ok = """
        {"id":"c","object":"chat.completion","model":"m","choices":[{"index":0,"message":{"role":"assistant",\
        "content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":2,"total_tokens":7}}
        """

    private static let empty = """
        {"id":"c","object":"chat.completion","model":"m","choices":[{"index":0,"message":{"role":"assistant",\
        "content":null},"finish_reason":"length"}],"usage":{"prompt_tokens":5,"completion_tokens":16,"total_tokens":21,\
        "completion_tokens_details":{"reasoning_tokens":16}}}
        """

    private static let refusal = """
        {"error":{"message":"Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead.",\
        "type":"invalid_request_error","param":"max_tokens","code":"unsupported_parameter"}}
        """

    private struct Rig {
        let upstream: MockUpstreamServer
        let service: GatewayService
        let book: GatewayProfileBook
        let provider: GatewayProvider
        let token: String
        let workspace = WorkspaceID("w")

        func stop() {
            service.stop()
            upstream.stop()
        }

        func sent(_ index: Int) -> GatewayJSON? {
            upstream.requests.indices.contains(index) ? GatewayJSON.parse(upstream.requests[index].body) : nil
        }

        func record() async throws -> GatewayRequestRecord {
            try #require(await service.telemetry.records(for: workspace).last)
        }

        var profile: GatewayModelProfile? { book.profile(GatewayProfileKey(provider: provider.id, model: "m")) }
    }

    private func rig(
        wire: GatewayWireProtocol = .openAIChat,
        secrets: GatewaySecrets? = nil,
        _ script: @escaping @Sendable (GatewayHTTPRequest, Int) -> MockReply
    ) async throws -> Rig {
        let upstream = try await MockUpstreamServer.start(script)
        var provider = GatewayFixtures.provider("lab", wire: wire, base: upstream.baseURL + (wire == .anthropicMessages ? "" : "/v1"))
        provider.discovered = ["m"]
        let book = GatewayProfileBook()
        let configuration = GatewayConfiguration(
            port: 0, providers: [provider],
            aliases: [GatewayModelAlias(alias: "fast", primary: GatewayRouteTarget(provider: provider.id, model: "m"))]
        )
        let service = GatewayService(
            configuration: configuration,
            secrets: secrets ?? .inMemory([GatewaySecrets.reference(for: provider.id): "sk"]),
            tokens: GatewayTokens(ownerToken: "udgw-owner"),
            profiles: book
        )
        await service.start()
        return Rig(upstream: upstream, service: service, book: book, provider: provider, token: service.tokens.token(for: WorkspaceID("w")))
    }

    private func chat(_ rig: Rig, _ body: String) async throws -> GatewayReply {
        try await GatewayTestClient.send(rig.service, "POST", "/v1/chat/completions", token: rig.token, body: body)
    }

    @Test("a refused token-limit name is renamed and sent once more, named in the notes, and sent right the first time after")
    func correctsAndRemembers() async throws {
        let rig = try await rig { request, _ in
            GatewayJSON.parse(request.body)?["max_tokens"] != nil ? .json(400, Self.refusal) : .json(200, Self.ok)
        }
        defer { rig.stop() }
        let body = #"{"model":"fast","messages":[{"role":"user","content":"hi"}],"max_tokens":300}"#

        let first = try await chat(rig, body)
        #expect(first.status == 200)
        #expect(first.text == Self.ok)
        #expect(rig.upstream.requests.count == 2)
        #expect(rig.sent(1)?.text == #"{"model":"m","messages":[{"role":"user","content":"hi"}],"max_completion_tokens":300}"#)
        let noted = try await rig.record()
        #expect(noted.notes.contains { $0.contains("refused max_tokens") && $0.contains("sent max_completion_tokens in place of max_tokens") })
        #expect(rig.profile?.tokenLimitParameter == GatewayFact(.maxCompletionTokens, source: .learned, at: try #require(rig.profile?.tokenLimitParameter?.at)))

        let second = try await chat(rig, body)
        #expect(second.status == 200)
        #expect(rig.upstream.requests.count == 3)
        #expect(rig.sent(2)?["max_completion_tokens"]?.int == 300)
        let upFront = try await rig.record()
        #expect(upFront.notes.contains { $0.contains("Sent max_completion_tokens in place of max_tokens") })
    }

    @Test("a correction is tried once: a second refusal goes back to the client as it was")
    func correctsOnlyOnce() async throws {
        let rig = try await rig { _, _ in .json(400, Self.refusal, headers: ["retry-after": "7"]) }
        defer { rig.stop() }
        let reply = try await chat(rig, #"{"model":"fast","messages":[],"max_tokens":3}"#)
        #expect(reply.status == 400)
        #expect(reply.text == Self.refusal)
        #expect(rig.upstream.requests.count == 2)
        #expect(rig.profile == nil)
    }

    @Test("an empty retry that is refused fails over to the alias's next route")
    func emptyRetryFailsOver() async throws {
        let upstream = try await MockUpstreamServer.start { _, index in
            if index == 0 { return .json(200, Self.empty) }
            if index == 1 { return .json(429, #"{"error":{"message":"slow down","type":"rate_limit_error"}}"#) }
            return .json(200, Self.ok)
        }
        defer { upstream.stop() }
        let first = GatewayFixtures.provider("first", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let second = GatewayFixtures.provider("second", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let alias = GatewayModelAlias(
            alias: "fast", primary: GatewayRouteTarget(provider: first.id, model: "m"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "m")]
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [first, second], aliases: [alias]), secrets: [
            GatewaySecrets.reference(for: first.id): "sk1", GatewaySecrets.reference(for: second.id): "sk2",
        ])
        defer { service.stop() }
        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: service.tokens.token(for: WorkspaceID("w")),
            body: #"{"model":"fast","messages":[],"max_completion_tokens":16}"#
        )
        #expect(reply.status == 200)
        #expect(reply.text == Self.ok)
        #expect(upstream.requests.count == 3)
    }

    @Test("an empty answer that spent its limit reasoning is sent again once with a larger limit, and the client sees only the answer")
    func retriesEmpty() async throws {
        let rig = try await rig { request, _ in
            (GatewayJSON.parse(request.body)?["max_completion_tokens"]?.int ?? 0) <= 16 ? .json(200, Self.empty) : .json(200, Self.ok)
        }
        defer { rig.stop() }
        let reply = try await chat(rig, #"{"model":"fast","messages":[{"role":"user","content":"hi"}],"max_completion_tokens":16}"#)
        #expect(reply.status == 200)
        #expect(reply.text == Self.ok)
        #expect(rig.upstream.requests.count == 2)
        #expect(rig.sent(1)?["max_completion_tokens"]?.int == 1_024)
        let record = try await rig.record()
        #expect(record.notes.contains { $0.contains("answered nothing with an output limit of 16") })
        #expect(record.hops.first?.reason.contains("answered empty") == true)
        #expect(rig.profile?.minimumOutputBudget?.value == 1_024)

        _ = try await chat(rig, #"{"model":"fast","messages":[{"role":"user","content":"hi"}],"max_completion_tokens":16}"#)
        #expect(rig.upstream.requests.count == 3)
        #expect(rig.sent(2)?["max_completion_tokens"]?.int == 1_024)
        let raised = try await rig.record()
        #expect(raised.notes.contains { $0.contains("Raised the output limit from 16 to 1024") })
    }

    @Test("an empty stream is held back, sent again with a larger limit, and the client receives one clean stream")
    func retriesEmptyStream() async throws {
        let emptyStream: [ServerSentEvent] = [
            ServerSentEvent(data: #"{"id":"a","object":"chat.completion.chunk","model":"m","choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"thinking"}}]}"#),
            ServerSentEvent(data: #"{"id":"a","object":"chat.completion.chunk","model":"m","choices":[{"index":0,"delta":{},"finish_reason":"length"}]}"#),
            ServerSentEvent(data: #"{"id":"a","object":"chat.completion.chunk","model":"m","choices":[],"usage":{"prompt_tokens":5,"completion_tokens":16,"completion_tokens_details":{"reasoning_tokens":16}}}"#),
            ServerSentEvent(data: "[DONE]"),
        ]
        let answered: [ServerSentEvent] = [
            ServerSentEvent(data: #"{"id":"b","object":"chat.completion.chunk","model":"m","choices":[{"index":0,"delta":{"role":"assistant","content":"ok"}}]}"#),
            ServerSentEvent(data: #"{"id":"b","object":"chat.completion.chunk","model":"m","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#),
            ServerSentEvent(data: "[DONE]"),
        ]
        let rig = try await rig { _, index in .events(index == 0 ? emptyStream : answered) }
        defer { rig.stop() }
        let reply = try await chat(rig, #"{"model":"fast","stream":true,"messages":[{"role":"user","content":"hi"}],"max_completion_tokens":16}"#)
        #expect(reply.status == 200)
        #expect(!reply.text.contains("thinking"))
        #expect(reply.text.contains(#""content":"ok""#))
        #expect(rig.upstream.requests.count == 2)
        #expect(rig.sent(1)?["max_completion_tokens"]?.int == 1_024)
    }

    @Test("a stream with a generous limit is relayed at once and never held")
    func generousStreamIsNotHeld() async throws {
        let rig = try await rig { _, _ in
            .events([
                ServerSentEvent(data: #"{"id":"a","object":"chat.completion.chunk","model":"m","choices":[{"index":0,"delta":{},"finish_reason":"length"}]}"#),
                ServerSentEvent(data: "[DONE]"),
            ])
        }
        defer { rig.stop() }
        let reply = try await chat(rig, #"{"model":"fast","stream":true,"messages":[],"max_completion_tokens":64000}"#)
        #expect(reply.status == 200)
        #expect(rig.upstream.requests.count == 1)
    }

    @Test("the final error carries retry-after and the rate limit headers, translated or not")
    func passesRetryAfter() async throws {
        let rig = try await rig { _, _ in
            .json(429, #"{"error":{"message":"slow down","type":"rate_limit_error"}}"#,
                  headers: ["retry-after": "12", "x-ratelimit-remaining-requests": "0", "x-secret-thing": "no"])
        }
        defer { rig.stop() }
        let same = try await chat(rig, #"{"model":"fast","messages":[]}"#)
        #expect(same.status == 429)
        #expect(same.headers["retry-after"] == "12")
        #expect(same.headers["x-ratelimit-remaining-requests"] == "0")
        #expect(same.headers["x-secret-thing"] == nil)
        let translated = try await GatewayTestClient.send(
            rig.service, "POST", "/v1/messages", token: rig.token,
            body: #"{"model":"fast","max_tokens":5,"messages":[{"role":"user","content":"hi"}]}"#,
            headers: ["anthropic-version": "2023-06-01"]
        )
        #expect(translated.status == 429)
        #expect(translated.headers["retry-after"] == "12")
    }

    @Test("the same-protocol path names the effort an alias sets, which it used to do silently")
    func samePathNotes() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in .json(200, Self.ok) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        let alias = GatewayModelAlias(alias: "deep", primary: GatewayRouteTarget(provider: provider.id, model: "m", reasoningEffort: "high"))
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider], aliases: [alias]))
        defer { service.stop() }
        let workspace = WorkspaceID("w")
        _ = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: service.tokens.token(for: workspace), body: #"{"model":"deep","messages":[]}"#
        )
        let record = try #require(await service.telemetry.records(for: workspace).last)
        #expect(record.notes == ["Set the reasoning effort to high, as the alias deep asks."])
    }

    @Test("the provider key is read from the Keychain once, not on every request, and again after it changes")
    func cachesTheKey() async throws {
        let reads = Mutex(0)
        let secrets = GatewaySecrets(
            read: { _ in
                reads.withLock { $0 += 1 }
                return "sk"
            },
            write: { _, _ in }, delete: { _ in }
        )
        let rig = try await rig(secrets: secrets) { _, _ in .json(200, Self.ok) }
        defer { rig.stop() }
        for _ in 0 ..< 3 { _ = try await chat(rig, #"{"model":"fast","messages":[]}"#) }
        #expect(reads.withLock { $0 } == 1)
        #expect(rig.upstream.requests.allSatisfy { $0.headers["authorization"] == "Bearer sk" })
        rig.service.forgetKeys()
        _ = try await chat(rig, #"{"model":"fast","messages":[]}"#)
        #expect(reads.withLock { $0 } == 2)
    }

    @Test("applying a provider change forgets the cached key and reads the new reference")
    func configurationChangeRefreshesKey() async throws {
        let reads = Mutex<[String]>([])
        let secrets = GatewaySecrets(
            read: { reference in
                reads.withLock { $0.append(reference) }
                return reference == "old" ? "old-key" : "new-key"
            },
            write: { _, _ in }, delete: { _ in }
        )
        let upstream = try await MockUpstreamServer.start { _, _ in .json(200, Self.ok) }
        defer { upstream.stop() }
        var provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: upstream.baseURL + "/v1")
        provider.apiKeyRef = "old"
        let service = GatewayService(
            configuration: GatewayConfiguration(port: 0, providers: [provider]),
            secrets: secrets,
            tokens: GatewayTokens(ownerToken: "udgw-owner")
        )
        await service.start()
        defer { service.stop() }
        let token = service.tokens.token(for: WorkspaceID("w"))
        _ = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: token, body: #"{"model":"lab/m","messages":[]}"#)
        var changed = provider
        changed.apiKeyRef = "new"
        await service.apply(GatewayConfiguration(providers: [changed]))
        _ = try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: token, body: #"{"model":"lab/m","messages":[]}"#)
        #expect(reads.withLock { $0 } == ["old", "new"])
        #expect(upstream.requests.last?.headers["authorization"] == "Bearer new-key")
    }

    @Test("discovery keeps what the list declares in the profiles, and a failure is recorded on the provider")
    func discovery() async throws {
        let rig = try await rig { request, index in
            guard request.path.hasSuffix("/models") else { return .json(200, Self.ok) }
            return index == 0
                ? .json(200, #"{"data":[{"id":"m","context_length":64000,"top_provider":{"max_completion_tokens":8000},"pricing":{"prompt":"0.000001","completion":"0.000002"}}]}"#)
                : .json(401, #"{"error":{"message":"bad key","type":"auth"}}"#)
        }
        defer { rig.stop() }
        let found = try await rig.service.discover(rig.provider)
        #expect(found.map(\.model) == ["m"])
        #expect(rig.profile?.contextWindow?.value == 64_000)
        #expect(rig.profile?.contextWindow?.source == .declared)
        #expect(rig.profile?.inputPrice?.value == 1)
        #expect(rig.book.snapshot.catalogues[rig.provider.id]?.count == 1)
        #expect(rig.book.snapshot.catalogues[rig.provider.id]?.failure == nil)

        await #expect(throws: GatewayModelDiscoveryError.self) { try await rig.service.discover(rig.provider) }
        #expect(rig.book.snapshot.catalogues[rig.provider.id]?.failure?.contains("bad key") == true)
        #expect(rig.profile?.contextWindow?.value == 64_000)
        let launch = rig.service.launch(for: Session(workspaceID: WorkspaceID("w"), model: "gateway:fast"))
        #expect(launch?.definition?.maxOutputTokens == 8_000)
    }

    @Test("a probe that finds tool calls written as text marks the route, so its answers are repaired")
    func probeMarksTextToolCalls() async throws {
        let rig = try await rig { request, _ in
            let body = GatewayJSON.parse(request.body) ?? .null
            if body["stream"]?.bool == true {
                return .events([
                    ServerSentEvent(data: #"{"id":"s","object":"chat.completion.chunk","model":"m","choices":[{"index":0,"delta":{"content":"ok"}}]}"#),
                    ServerSentEvent(data: "[DONE]"),
                ])
            }
            if body["tools"] != nil {
                return .json(200, #"{"id":"t","object":"chat.completion","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"get_weather({\"city\":\"Paris\"})"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":9}}"#)
            }
            return .json(200, Self.ok)
        }
        defer { rig.stop() }
        #expect(await rig.service.routeHealth.writesToolCallsAsText("lab/m") == false)
        _ = await rig.service.probe(rig.provider, model: "m")
        #expect(rig.profile?.toolCalls?.value == .text)
        #expect(await rig.service.routeHealth.writesToolCallsAsText("lab/m"))
    }

    @Test("an output limit probe refusal skips the rest of the battery")
    func failedBudgetSkipsRemainingProbes() async throws {
        let rig = try await rig { _, _ in .json(401, #"{"error":{"message":"bad key","type":"auth"}}"#) }
        defer { rig.stop() }
        let report = await rig.service.probe(rig.provider, model: "m")
        #expect(rig.upstream.requests.count == 1)
        #expect(report.results.dropFirst().allSatisfy { $0.outcome == .skipped })
    }

    @Test("the probe battery learns the minimum budget, the tool field, parallel calls, stream usage and the reasoning parameter")
    func probeBattery() async throws {
        let rig = try await rig { request, _ in
            let body = GatewayJSON.parse(request.body) ?? .null
            if body["stream"]?.bool == true {
                return .events([
                    ServerSentEvent(data: #"{"id":"s","object":"chat.completion.chunk","model":"m","choices":[{"index":0,"delta":{"content":"ok"}}]}"#),
                    ServerSentEvent(data: #"{"id":"s","object":"chat.completion.chunk","model":"m","choices":[],"usage":{"prompt_tokens":5,"completion_tokens":2}}"#),
                    ServerSentEvent(data: "[DONE]"),
                ])
            }
            if body["max_tokens"] != nil { return .json(400, Self.refusal) }
            if body["tools"] != nil {
                let calls = body["parallel_tool_calls"]?.bool == true
                    ? #"[{"id":"a","type":"function","function":{"name":"get_weather","arguments":"{\"city\":\"Paris\"}"}},{"id":"b","type":"function","function":{"name":"get_weather","arguments":"{\"city\":\"Tokyo\"}"}}]"#
                    : #"[{"id":"a","type":"function","function":{"name":"get_weather","arguments":"{\"city\":\"Paris\"}"}}]"#
                return .json(200, #"{"id":"t","object":"chat.completion","model":"m","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":"#
                    + calls + #"},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":5,"completion_tokens":9}}"#)
            }
            return (body["max_completion_tokens"]?.int ?? 0) < 256 ? .json(200, Self.empty) : .json(200, Self.ok, headers: ["x-ratelimit-limit-requests": "500"])
        }
        defer { rig.stop() }
        let report = await rig.service.probe(rig.provider, model: "m")
        let profile = try #require(rig.profile)
        #expect(profile.minimumOutputBudget?.value == 256)
        #expect(profile.minimumOutputBudget?.source == .probed)
        #expect(profile.tokenLimitParameter?.value == .maxCompletionTokens)
        #expect(profile.tools?.value == true)
        #expect(profile.toolCalls?.value == .field)
        #expect(profile.parallelToolCalls?.value == true)
        #expect(profile.streamUsage?.value == true)
        #expect(profile.reasoning?.value.parameter == "reasoning_effort")
        #expect(profile.rateLimitHeaders?.value == ["x-ratelimit-limit-requests"])
        #expect(profile.inputPrice == nil)
        #expect(profile.probedAt != nil)
        #expect(report.results.map(\.outcome) == [.passed, .failed, .passed, .passed, .passed, .passed])
        #expect(report.requests == rig.upstream.requests.count)
        #expect(rig.upstream.requests.compactMap { GatewayJSON.parse($0.body)?["max_completion_tokens"]?.int }.allSatisfy { $0 <= 256 })
    }
}
