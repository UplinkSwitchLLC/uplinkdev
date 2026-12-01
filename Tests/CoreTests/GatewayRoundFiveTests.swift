import Foundation
import Synchronization
import Testing
@testable import Core

@Suite("Count tokens, refusal metadata, refused frames, protocol errors and interrupted bodies", .serialized)
struct GatewayRoundFiveTests {
    typealias Hold = GatewayStreamHoldTests

    static func countTokens(_ reply: MockReply) async throws -> (GatewayReply, String) {
        let upstream = try await MockUpstreamServer.start { _, _ in reply }
        defer { upstream.stop() }
        let (service, _) = await GatewayRefusalTests.service(upstream, key: GatewayRefusalTests.slashKey)
        defer { service.stop() }
        let body = GatewayJSON.fields([
            "model": .string("m"), "messages": .array([.fields(["role": .string("user"), "content": .string("hi")])]),
        ]).text
        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/messages/count_tokens", token: service.tokens.token(for: WorkspaceID("w")), body: body
        )
        return (reply, reply.text + reply.headers.values.joined(separator: " "))
    }

    @Test("a count_tokens refusal that echoes the key comes back redacted, with its status")
    func countTokensRefusal() async throws {
        let (reply, text) = try await Self.countTokens(
            .json(401, #"{"type":"error","error":{"type":"authentication_error","message":"bad \#(GatewayRefusalTests.escapedKey)"}}"#)
        )
        #expect(reply.status == 401)
        #expect(reply.text.contains(GatewaySecretRedaction.mark))
        #expect(!text.contains(GatewayRefusalTests.slashKey))
        #expect(!text.contains(GatewayRefusalTests.escapedKey))
    }

    @Test("a count_tokens answer passes on only a valid input_tokens, and anything else is estimated")
    func countTokensAnswer() async throws {
        let (valid, text) = try await Self.countTokens(
            .json(200, #"{"input_tokens":42,"note":"\#(GatewayRefusalTests.escapedKey)"}"#)
        )
        #expect(valid.status == 200)
        #expect(valid.json == .fields(["input_tokens": .integer(42)]))
        #expect(!text.contains("Slash"))
        let (odd, _) = try await Self.countTokens(.json(200, #"{"tokens":"many"}"#))
        #expect(odd.status == 200)
        #expect(odd.json?["input_tokens"]?.int != nil)
        #expect(odd.json?["tokens"] == nil)
    }

    @Test("a committed SSE refusal is written with the client's own encoder, never the upstream event name")
    func committedRefusalEncoding() async throws {
        let error = "event: oops_custom_name\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"busy\"}}\n\n"
        let run = try await GatewayStreamFramingTests.run(GatewayStreamFramingTests.start + error)
        #expect(run.reply.text.hasPrefix(GatewayStreamFramingTests.start))
        #expect(!run.reply.text.contains("oops_custom_name"))
        #expect(run.reply.text.contains("event: error"))
        #expect(run.reply.text.contains("busy"))
    }

    @Test("the final refusal carries only validated rate-limit headers, and their names are not learned from a refusal")
    func rateLimitMetadata() async throws {
        let key = Hold.key
        let upstream = try await MockUpstreamServer.start { _, _ in
            .json(429, #"{"type":"error","error":{"type":"rate_limit_error","message":"slow"}}"#, headers: [
                "retry-after": "30", "x-ratelimit-remaining-requests": "0", "x-ratelimit-reset-tokens": "6m0s",
                "x-ratelimit-note": "ask \(key)", "x-ratelimit-weird": "soon",
            ])
        }
        defer { upstream.stop() }
        let (service, provider) = await GatewayRefusalTests.service(upstream, key: key)
        defer { service.stop() }
        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")),
            body: Hold.body.setting("stream", to: nil).text
        )
        #expect(reply.status == 429)
        #expect(reply.headers["retry-after"] == "30")
        #expect(reply.headers["x-ratelimit-remaining-requests"] == "0")
        #expect(reply.headers["x-ratelimit-reset-tokens"] == "6m0s")
        #expect(reply.headers["x-ratelimit-note"] == nil)
        #expect(reply.headers["x-ratelimit-weird"] == nil)
        #expect(service.profiles.snapshot[GatewayProfileKey(provider: provider.id, model: "m")]?.rateLimitHeaders == nil)
    }

    @Test("a refused frame after the deadline puts only the refusal into the stream, not the frame's id or model")
    func refusedFrameAfterCommit() async throws {
        let block = "data: {\"promptFeedback\":{\"blockReason\":\"SAFETY\"},\"responseId\":\"resp-MARKER\",\"modelVersion\":\"model-MARKER\"}\n\n"
        let upstream = try await MockUpstreamServer.start { _, _ in
            .script { responder in
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                try await responder.send(Data(": ping\n\n".utf8))
                try await Task.sleep(for: .milliseconds(400))
                try await responder.send(Data(block.utf8))
                await responder.end()
            }
        }
        defer { upstream.stop() }
        let gemini = GatewayFixtures.provider("gem", wire: .gemini, base: upstream.baseURL)
        let service = await Hold.service([gemini], alias: Hold.alias(gemini), deadline: .milliseconds(150), captures: true)
        defer { service.stop() }
        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")), body: Hold.body.text
        )
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        let captured = String(decoding: await service.telemetry.all().first?.responseBody ?? Data(), as: UTF8.self)
        #expect(reply.status == 200)
        #expect(reply.text.contains("SAFETY"))
        #expect(!reply.text.contains("MARKER"))
        #expect(!captured.contains("MARKER"))
    }

    @Test("an error event with no data keeps its name and is a refusal")
    func datalessErrorEvent() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in .stream("event: error\n\n") }
        defer { upstream.stop() }
        let (service, _) = await GatewayRefusalTests.service(upstream, key: Hold.key)
        defer { service.stop() }
        let failure = await #expect(throws: NativeModelFailure.self) {
            _ = try await NativeUpstreamFailureTests.client(service).stream(Hold.body) { _ in }
        }
        #expect(failure?.status == 500)
        var framer = SSEEventFramer()
        let frames = framer.append(Data("event: error\n\n".utf8))
        #expect(frames.first?.name == "error")
        #expect(frames.first?.event == nil)
    }

    @Test("a Responses response.failed keeps its protocol's status, and a Gemini prompt block stays a 400")
    func protocolStatuses() {
        let failed = GatewayUpstreamRefusal.answered(
            Data(#"{"type":"response.failed","response":{"error":{"code":"rate_limit_exceeded","message":"slow"}}}"#.utf8),
            from: .frame(event: "response.failed"), headers: GatewayHTTPHeaders(), wire: .openAIResponses, secrets: []
        )
        #expect(failed.failure.status == OpenAIResponsesCodec.status(forCode: "rate_limit_exceeded"))
        #expect(failed.failure.message == "slow")
        let block = GatewayUpstreamRefusal.answered(
            Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8), from: .frame(event: nil),
            headers: GatewayHTTPHeaders(), wire: .gemini, secrets: []
        )
        #expect(block.failure.status == 400)
        #expect(block.failure.kind == "SAFETY")
    }

    @Test("a numeric credential is redacted where the provider echoes it as a number")
    func numericCredential() {
        let refusal = GatewayUpstreamRefusal.answered(
            Data(#"{"error":{"message":"bad","code":123456789}}"#.utf8), from: .status(401),
            headers: GatewayHTTPHeaders(), wire: .openAIChat, secrets: ["123456789"]
        )
        #expect(!String(decoding: refusal.body ?? Data(), as: UTF8.self).contains("123456789"))
    }

    @Test("an interrupted non-streamed body fails over like any unreached route")
    func interruptedBodyFailsOver() async throws {
        let broken = GatewayFixtures.provider("broken", wire: .anthropicMessages, base: "http://broken.invalid")
        let spare = GatewayFixtures.provider("spare", wire: .anthropicMessages, base: "http://spare.invalid")
        let service = GatewayService(
            configuration: GatewayConfiguration(port: 0, providers: [broken, spare], aliases: [Hold.alias(broken, fallback: spare)]),
            secrets: .inMemory(), tokens: GatewayTokens(ownerToken: "udgw-owner"), upstream: BreaksBody()
        )
        await service.start()
        defer { service.stop() }
        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")),
            body: Hold.body.setting("stream", to: nil).text
        )
        #expect(reply.status == 200)
        #expect(reply.text.contains("ok"))
        let record = await service.telemetry.all().first
        #expect(record?.hops.first?.status == 502)
    }

    @Test("the streaming probe classifies a 2xx JSON error by its content type, not as a stream with no usage")
    func probeStreamJSONError() async {
        let provider = GatewayFixtures.provider("p", wire: .anthropicMessages, base: "http://probe.invalid")
        let probe = GatewayModelProbe(provider: provider, model: "m", apiKey: nil, upstream: JSONForStreams(), book: GatewayProfileBook())
        let report = await probe.run()
        let usage = report.results.first { $0.name == "Usage in a stream" }
        #expect(usage?.outcome == .failed)
        #expect(usage?.detail.contains("busy") == true)
    }

    @Test("an SSE event named ping starts nothing on Anthropic Messages and Responses, so the error after it fails over")
    func namedPings() async throws {
        try await GatewayStreamReviewTests.pingThenError(
            wire: .anthropicMessages,
            ping: "event: ping\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"m1\",\"model\":\"m\"}}\n\n",
            error: Hold.errorFrame("api_error", "down")
        )
        try await GatewayStreamReviewTests.pingThenError(
            wire: .openAIResponses,
            ping: "event: ping\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"r1\"}}\n\n",
            error: "event: error\ndata: {\"type\":\"error\",\"error\":{\"code\":\"server_error\",\"message\":\"down\"}}\n\n"
        )
    }
}

private struct BreaksBody: GatewayUpstream {
    struct Lost: Error {}

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let headers = GatewayHTTPHeaders(["content-type": "application/json"])
        if request.url.host == "broken.invalid" {
            return GatewayUpstreamResponse(status: 200, headers: headers, body: AsyncThrowingStream { continuation in
                continuation.yield(Data(#"{"id":"msg_1","type":"mess"#.utf8))
                continuation.finish(throwing: Lost())
            })
        }
        let answer = #"{"id":"msg_2","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}"#
        return GatewayUpstreamResponse(status: 200, headers: headers, body: AsyncThrowingStream { continuation in
            continuation.yield(Data(answer.utf8))
            continuation.finish()
        })
    }
}

private struct JSONForStreams: GatewayUpstream {
    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let streams = GatewayJSON.parse(request.body)?["stream"]?.bool == true
        let text = streams
            ? #"{"type":"error","error":{"type":"overloaded_error","message":"busy"}}"#
            : #"{"id":"msg_1","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}"#
        return GatewayUpstreamResponse(
            status: 200, headers: GatewayHTTPHeaders(["content-type": "application/json"]),
            body: AsyncThrowingStream { continuation in
                continuation.yield(Data(text.utf8))
                continuation.finish()
            }
        )
    }
}
