import Foundation
import Testing
@testable import Core

@Suite("A committed refusal is the original frame, sanitised; validated metadata; breaks before commit fail over", .serialized)
struct GatewayRoundSixTests {
    typealias Hold = GatewayStreamHoldTests

    static func run(
        provider wire: GatewayWireProtocol, client: GatewayWireProtocol, stream text: String
    ) async throws -> (reply: GatewayReply, everything: String) {
        let upstream = try await MockUpstreamServer.start { _, _ in .stream(text) }
        defer { upstream.stop() }
        let base = wire == .anthropicMessages || wire == .gemini ? upstream.baseURL : upstream.baseURL + "/v1"
        let provider = GatewayFixtures.provider("echo", wire: wire, base: base)
        let service = await GatewayFixtures.service(
            GatewayConfiguration(providers: [provider], aliases: [Hold.alias(provider)], capturesBodies: true),
            secrets: [GatewaySecrets.reference(for: provider.id): Hold.key]
        )
        defer { service.stop() }
        let messages = GatewayJSON.array([.fields(["role": .string("user"), "content": .string("hi")])])
        let (path, body): (String, GatewayJSON) = switch client {
        case .anthropicMessages: ("/v1/messages", Hold.body)
        case .openAIResponses: ("/v1/responses", .fields(["model": .string("m"), "stream": .bool(true), "input": .string("hi")]))
        default: ("/v1/chat/completions", .fields(["model": .string("m"), "stream": .bool(true), "messages": messages]))
        }
        let reply = try await GatewayTestClient.send(service, "POST", path, token: service.tokens.token(for: WorkspaceID("w")), body: body.text)
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        let record = await service.telemetry.all().first
        return (reply, Hold.everything(record, await service.routeHealth.snapshot()) + reply.text)
    }

    static func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    @Test("Responses: a refusal after a valid prefix keeps the stream's id and sequence and adds no second opening")
    func responsesSameWire() async throws {
        let stream = """
            event: response.created
            data: {"type":"response.created","sequence_number":0,"response":{"id":"resp_one","status":"in_progress"}}

            event: response.output_text.delta
            data: {"type":"response.output_text.delta","sequence_number":1,"item_id":"msg_a","output_index":0,"content_index":0,"delta":"Half"}

            event: response.failed
            data: {"type":"response.failed","sequence_number":2,"response":{"id":"resp_one","status":"failed","error":{"code":"server_error","message":"down \(Hold.key)"}}}


            """
        let run = try await Self.run(provider: .openAIResponses, client: .openAIResponses, stream: stream)
        #expect(run.reply.status == 200)
        #expect(Self.occurrences(of: "response.created", in: run.reply.text) == 2)
        #expect(Self.occurrences(of: "response.in_progress", in: run.reply.text) == 0)
        #expect(Set(run.reply.text.matches(of: /"id":"(resp_[^"]*)"/).map { String($0.output.1) }) == ["resp_one"])
        #expect(run.reply.text.contains(#""sequence_number":2"#))
        #expect(run.reply.text.contains("event: response.failed"))
        #expect(run.reply.text.contains(GatewaySecretRedaction.mark))
        #expect(!run.everything.lowercased().contains(Hold.key.lowercased()))
    }

    @Test("Chat Completions: a refusal after a valid prefix adds no second opening chunk under another id")
    func chatSameWire() async throws {
        let stream = """
            data: {"id":"chatcmpl-one","object":"chat.completion.chunk","model":"m","choices":[{"index":0,"delta":{"role":"assistant","content":"Half"}}]}

            data: {"error":{"message":"down \(Hold.key)","type":"server_error","code":503}}


            """
        let run = try await Self.run(provider: .openAIChat, client: .openAIChat, stream: stream)
        #expect(run.reply.status == 200)
        #expect(Self.occurrences(of: "chat.completion.chunk", in: run.reply.text) == 1)
        #expect(Self.occurrences(of: "chatcmpl-", in: run.reply.text) == 1)
        #expect(run.reply.text.contains("down " + GatewaySecretRedaction.mark))
        #expect(!run.everything.lowercased().contains(Hold.key.lowercased()))
    }

    @Test("a translated refusal goes through the live encoder: one completion id and one opening")
    func translatedPair() async throws {
        let error = Hold.errorFrame("overloaded_error", "busy for \(Hold.key)")
        let run = try await Self.run(provider: .anthropicMessages, client: .openAIChat, stream: GatewayStreamFramingTests.start + error)
        let ids = Set(run.reply.text.matches(of: /"id":"([^"]+)"/).map { String($0.output.1) })
        #expect(ids.count == 1)
        #expect(Self.occurrences(of: #""role":"assistant""#, in: run.reply.text) == 1)
        #expect(run.reply.text.contains("Half"))
        #expect(run.reply.text.contains("busy for " + GatewaySecretRedaction.mark))
        #expect(!run.everything.lowercased().contains(Hold.key.lowercased()))
    }

    @Test("count_tokens refuses a fractional or negative input_tokens and estimates instead")
    func countTokensExactInteger() async throws {
        let (fraction, _) = try await GatewayRoundFiveTests.countTokens(.json(200, #"{"input_tokens":12.5}"#))
        #expect(fraction.json?["input_tokens"]?.int != 12)
        let (negative, _) = try await GatewayRoundFiveTests.countTokens(.json(200, #"{"input_tokens":-0.5}"#))
        #expect((negative.json?["input_tokens"]?.int ?? 0) > 0)
        let (large, _) = try await GatewayRoundFiveTests.countTokens(.json(200, #"{"input_tokens":1e3}"#))
        #expect(large.json?["input_tokens"]?.int != 1_000)
    }

    @Test("only known rate-limit headers with finite values survive, and a dropped Retry-After sets no cooldown")
    func validatedMetadata() {
        let headers = GatewayHTTPHeaders([
            "x-ratelimit-foo": "5", "x-ratelimit-remaining-requests": "5", "retry-after": "inf", "x-ratelimit-limit-tokens": "nan",
        ])
        let refusal = GatewayUpstreamRefusal.answered(
            Data(#"{"type":"error","error":{"type":"rate_limit_error","message":"slow"}}"#.utf8), from: .status(429),
            headers: headers, wire: .anthropicMessages, secrets: []
        )
        #expect(refusal.rateLimits["x-ratelimit-remaining-requests"] == "5")
        #expect(refusal.rateLimits["x-ratelimit-foo"] == nil)
        #expect(refusal.rateLimits["x-ratelimit-limit-tokens"] == nil)
        #expect(refusal.rateLimits["retry-after"] == nil)
        #expect(refusal.retryAfter == nil)
        let named = GatewayUpstreamRefusal.answered(
            Data(#"{"type":"error","error":{"type":"api_error","message":"x"}}"#.utf8), from: .frame(event: "custom-\(Hold.key)"),
            headers: GatewayHTTPHeaders(), wire: .anthropicMessages, secrets: [Hold.key]
        )
        #expect(named.source == .frame(event: "error"))
        #expect(!String(decoding: named.sameWireFrame, as: UTF8.self).contains(Hold.key))
    }

    @Test("a stream held for the empty-answer retry that breaks after message_start fails over to the fallback")
    func heldStartThenBreak() async throws {
        let priced = GatewayModelDefinition(model: "m", inputPrice: 2, outputPrice: 10)
        let first = GatewayFixtures.provider("broken", wire: .anthropicMessages, base: "http://broken.invalid", models: [priced])
        let spare = GatewayFixtures.provider("spare", wire: .anthropicMessages, base: "http://spare.invalid")
        let service = GatewayService(
            configuration: GatewayConfiguration(port: 0, providers: [first, spare], aliases: [Hold.alias(first, fallback: spare)]),
            secrets: .inMemory(), tokens: GatewayTokens(ownerToken: "udgw-owner"), upstream: BreaksAfterStart()
        )
        await service.start()
        defer { service.stop() }
        let response = try await NativeUpstreamFailureTests.client(service).stream(Hold.body) { _ in }
        #expect(response.parts == [.text("ok")])
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        #expect(await service.telemetry.all().first?.hops.first?.status == 502)
        let spent = await service.spend.snapshot().spent(on: GatewayBudgetLedger.day(of: Date()))
        #expect(spent >= 1.9, "the interrupted attempt's reported input was charged")
        #expect((await service.routeHealth.snapshot()["broken/m"]?.successes ?? 0) == 0)
    }

    @Test("a heartbeat-only streaming probe teaches no rate-limit header names")
    func heartbeatProbe() async {
        let provider = GatewayFixtures.provider("p", wire: .anthropicMessages, base: "http://probe.invalid")
        let book = GatewayProfileBook()
        let probe = GatewayModelProbe(provider: provider, model: "m", apiKey: nil, upstream: HeartbeatStreams(), book: book)
        _ = await probe.run()
        #expect(book.snapshot[GatewayProfileKey(provider: provider.id, model: "m")]?.rateLimitHeaders == nil)
    }
}

@Suite("The protected-folder guard and letter case", .scratchDirectory)
struct ProtectedUserFoldersCaseTests {
    @Test("a link written with other letter case still leads into Documents")
    func otherCase() throws {
        let home = TestScratch.unique("home")
        try FileManager.default.createDirectory(atPath: home + "/Documents/Vault", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home + "/.config", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/.config/vault", withDestinationPath: home + "/documents/Vault")
        try FileManager.default.createSymbolicLink(atPath: home + "/.config/docs", withDestinationPath: home + "/DOCUMENTS")
        #expect(ProtectedUserFolders.leadsInto(home + "/.config/vault", home: home))
        #expect(ProtectedUserFolders.leadsInto(home + "/.config/docs/anything", home: home))
        #expect(!ProtectedUserFolders.leadsInto(home + "/.config", home: home))
    }
}

private struct BreaksAfterStart: GatewayUpstream {
    struct Lost: Error {}

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let headers = GatewayHTTPHeaders(["content-type": "text/event-stream"])
        if request.url.host == "broken.invalid" {
            let start = #"event: message_start"# + "\n"
                + #"data: {"type":"message_start","message":{"id":"msg_x","model":"m","usage":{"input_tokens":1000000,"output_tokens":0}}}"# + "\n\n"
            return GatewayUpstreamResponse(status: 200, headers: headers, body: AsyncThrowingStream { continuation in
                continuation.yield(Data(start.utf8))
                continuation.finish(throwing: Lost())
            })
        }
        guard case .events(let events) = NativeUpstreamFailureTests.answer("ok") else { throw Lost() }
        return GatewayUpstreamResponse(status: 200, headers: headers, body: AsyncThrowingStream { continuation in
            continuation.yield(events.reduce(Data()) { $0 + $1.encoded })
            continuation.finish()
        })
    }
}

private struct HeartbeatStreams: GatewayUpstream {
    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let streams = GatewayJSON.parse(request.body)?["stream"]?.bool == true
        let text = streams
            ? ": ping\n\n: ping\n\n"
            : #"{"id":"msg_1","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}"#
        let headers = streams
            ? GatewayHTTPHeaders(["content-type": "text/event-stream", "x-ratelimit-remaining-requests": "5"])
            : GatewayHTTPHeaders(["content-type": "application/json"])
        return GatewayUpstreamResponse(status: 200, headers: headers, body: AsyncThrowingStream { continuation in
            continuation.yield(Data(text.utf8))
            continuation.finish()
        })
    }
}
