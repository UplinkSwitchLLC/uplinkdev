import Foundation
import Testing
@testable import Core

@Suite("Every way a provider says no becomes one sanitised refusal", .serialized)
struct GatewayRefusalTests {
    typealias Hold = GatewayStreamHoldTests

    static let slashKey = "Key/With/Slash-77"
    static let escapedKey = #"Key\/With\/Slash-77"#

    static func service(_ upstream: MockUpstreamServer, key: String, captures: Bool = true) async -> (GatewayService, GatewayProvider) {
        let provider = GatewayFixtures.provider("echo", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await GatewayFixtures.service(
            GatewayConfiguration(providers: [provider], aliases: [Hold.alias(provider)], capturesBodies: captures),
            secrets: [GatewaySecrets.reference(for: provider.id): key]
        )
        return (service, provider)
    }

    static func everything(_ service: GatewayService, _ reply: GatewayReply) async -> String {
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        let record = await service.telemetry.all().first
        return Hold.everything(record, await service.routeHealth.snapshot()) + reply.text
    }

    static func chatBody(stream: Bool) -> String {
        GatewayJSON.fields([
            "model": .string("m"), "stream": .bool(stream),
            "messages": .array([.fields(["role": .string("user"), "content": .string("hi")])]),
        ]).text
    }

    @Test("an HTTP error that echoes a key written with JSON escapes is redacted on the same protocol and when translated", arguments: [GatewayWireProtocol.anthropicMessages, .openAIChat])
    func httpErrorWithEscapedKey(client: GatewayWireProtocol) async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in
            .json(401, #"{"type":"error","error":{"type":"authentication_error","message":"bad key \#(Self.escapedKey)"}}"#)
        }
        defer { upstream.stop() }
        let (service, _) = await Self.service(upstream, key: Self.slashKey)
        defer { service.stop() }
        let reply = client == .anthropicMessages
            ? try await GatewayTestClient.send(service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")), body: Hold.body.text)
            : try await GatewayTestClient.send(service, "POST", "/v1/chat/completions", token: service.tokens.token(for: WorkspaceID("w")), body: Self.chatBody(stream: false))
        let text = await Self.everything(service, reply)
        #expect(reply.status == 401)
        #expect(reply.text.contains("bad key " + GatewaySecretRedaction.mark))
        #expect(!text.contains(Self.slashKey))
        #expect(!text.contains(Self.escapedKey))
    }

    @Test("a 2xx error envelope is a refusal: not forwarded or captured raw, not accepted, and a pending correction is not learned")
    func errorEnvelopeInASuccess() async throws {
        let key = Hold.key
        let upstream = try await MockUpstreamServer.start { _, index in
            if index == 0 {
                return .json(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"temperature: not supported by this model"}}"#)
            }
            return .json(200, #"{"type":"error","error":{"type":"overloaded_error","message":"down for \#(key)"}}"#)
        }
        defer { upstream.stop() }
        let (service, provider) = await Self.service(upstream, key: key)
        defer { service.stop() }
        let body = GatewayJSON.fields([
            "model": .string("m"), "max_tokens": .integer(64), "temperature": .decimal(0.5),
            "messages": .array([.fields(["role": .string("user"), "content": .string("hi")])]),
        ]).text

        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")), body: body
        )
        let text = await Self.everything(service, reply)
        #expect(reply.status == 529)
        #expect(reply.text.contains("down for " + GatewaySecretRedaction.mark))
        #expect(!text.lowercased().contains(key.lowercased()))
        #expect(upstream.requests.count == 2)
        #expect(await service.telemetry.all().first?.status == 529)
        #expect(service.profiles.snapshot[GatewayProfileKey(provider: provider.id, model: "m")]?.refusedParameters == nil)
        #expect((await service.routeHealth.snapshot()["echo/m"]?.successes ?? 0) == 0)
    }

    @Test("an undecodable 2xx body is a refusal that names what came back, redacted")
    func undecodableSuccess() async throws {
        let key = Hold.key
        let upstream = try await MockUpstreamServer.start { _, _ in .json(200, #"{"unexpected":"shape with \#(key)"}"#) }
        defer { upstream.stop() }
        let (service, _) = await Self.service(upstream, key: key)
        defer { service.stop() }
        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")),
            body: Hold.body.setting("stream", to: nil).text
        )
        let text = await Self.everything(service, reply)
        #expect(reply.status == 502)
        #expect(reply.text.contains("is not a"))
        #expect(!text.lowercased().contains(key.lowercased()))
    }

    @Test("an error event with an empty object falls back to the redacted payload as its message")
    func emptyErrorEvent() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in .stream("event: error\ndata: {}\n\n") }
        defer { upstream.stop() }
        let (service, _) = await Self.service(upstream, key: Hold.key)
        defer { service.stop() }
        let failure = await #expect(throws: NativeModelFailure.self) {
            _ = try await NativeUpstreamFailureTests.client(service).stream(Hold.body) { _ in }
        }
        #expect(failure?.message == "{}")
        #expect(failure?.status == 500)
    }

    @Test("an early SSE refusal keeps the provider's Retry-After, and the route is held for it")
    func earlyRefusalRetryAfter() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in
            .script { responder in
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream", "retry-after": "120"]))
                try await responder.send(Data(Hold.errorFrame("overloaded_error", "Overloaded").utf8))
                await responder.end()
            }
        }
        defer { upstream.stop() }
        let (service, _) = await Self.service(upstream, key: Hold.key)
        defer { service.stop() }
        _ = try? await NativeUpstreamFailureTests.client(service).stream(Hold.body) { _ in }
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        let cooling = await service.routeHealth.snapshot()["echo/m"]?.coolingUntil
        let until = try #require(cooling)
        #expect(until.timeIntervalSinceNow > 90)
    }

    @Test("an empty-answer retry never raises the limit past a cap the provider stated on the corrective retry")
    func emptyRetryHonoursCorrectiveCap() async throws {
        let upstream = try await MockUpstreamServer.start { _, index in
            if index == 0 {
                return .json(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: must be at most 200"}}"#)
            }
            return .stream("""
                event: message_start
                data: {"type":"message_start","message":{"id":"msg_1","model":"m","usage":{"input_tokens":1,"output_tokens":0}}}

                event: message_delta
                data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"},"usage":{"output_tokens":200}}

                event: message_stop
                data: {"type":"message_stop"}


                """)
        }
        defer { upstream.stop() }
        let (service, _) = await Self.service(upstream, key: Hold.key)
        defer { service.stop() }
        let body = Hold.body.setting("max_tokens", to: .integer(1_000)).text

        _ = try await GatewayTestClient.send(service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")), body: body)
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        #expect(upstream.requests.count == 2)
        #expect(GatewayJSON.parse(upstream.requests[1].body)?["max_tokens"]?.int == 200)
    }

    @Test("a minimum budget is learned only from a retry the route accepted")
    func minimumBudgetNeedsAcceptance() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in .stream(": ping\n\n") }
        defer { upstream.stop() }
        let (service, provider) = await Self.service(upstream, key: Hold.key)
        defer { service.stop() }
        let body = Hold.body.setting("max_tokens", to: .integer(200)).text

        _ = try await GatewayTestClient.send(service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")), body: body)
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        #expect(upstream.requests.count == 2)
        #expect(service.profiles.snapshot[GatewayProfileKey(provider: provider.id, model: "m")]?.minimumOutputBudget == nil)
    }

    @Test("Chat Completions frames with placeholder fields or a ping event name start nothing, so the error after them fails over")
    func chatPlaceholders() async throws {
        try await GatewayStreamReviewTests.pingThenError(
            wire: .openAIChat,
            ping: "data: {\"choices\":[],\"usage\":null}\n\nevent: ping\ndata: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{}}]}\n\n",
            error: "data: {\"error\":{\"message\":\"down\",\"type\":\"server_error\",\"code\":503}}\n\n"
        )
    }

    @Test("Gemini frames with placeholder fields or a ping event name start nothing, so the error after them fails over")
    func geminiPlaceholders() async throws {
        try await GatewayStreamReviewTests.pingThenError(
            wire: .gemini,
            ping: "data: {\"candidates\":[],\"usageMetadata\":null}\n\nevent: ping\ndata: {\"candidates\":[{\"content\":{\"parts\":[]}}]}\n\n",
            error: "data: {\"error\":{\"code\":503,\"message\":\"down\",\"status\":\"UNAVAILABLE\"}}\n\n"
        )
    }
}

@Suite("The refusal constructor")
struct GatewayUpstreamRefusalTests {
    let key = "Constructor-Key-0099"

    @Test("decoded values are redacted, so escapes cannot hide a key, and the bytes are re-encoded from them")
    func decodedRedaction() {
        let payload = Data(#"{"type":"error","error":{"type":"bad_Constructor-Key-0099","message":"no \/ Constructor-Key-0099"}}"#.utf8)
        let refusal = GatewayUpstreamRefusal.answered(
            payload, from: .status(403), headers: GatewayHTTPHeaders(), wire: .anthropicMessages, secrets: [key]
        )
        let bytes = String(decoding: refusal.body ?? Data(), as: UTF8.self)
        #expect(!bytes.contains(key))
        #expect(!refusal.failure.kind.contains(key))
        #expect(refusal.failure.message == "no / " + GatewaySecretRedaction.mark)
        #expect(refusal.failure.status == 403)
        #expect(refusal.forwardableBody != nil)
        #expect(!refusal.accepted)
    }

    @Test("plain text is redacted before it is cut, so a key on the boundary is not left half visible")
    func redactBeforeTruncating() {
        let text = String(repeating: "x", count: GatewayUpstreamRefusal.messageLimit - 5) + key + " tail"
        let refusal = GatewayUpstreamRefusal.answered(
            Data(text.utf8), from: .status(500), headers: GatewayHTTPHeaders(), wire: .openAIChat, secrets: [key]
        )
        #expect(!refusal.failure.message.contains("Constructor"))
        #expect(refusal.failure.message.count <= GatewayUpstreamRefusal.messageLimit)
        #expect(refusal.forwardableBody == nil)
    }

    @Test("a frame or a 2xx envelope takes its status from the error, and Retry-After is carried")
    func statusAndRetryAfter() {
        let now = Date(timeIntervalSince1970: 1_000)
        let frame = GatewayUpstreamRefusal.answered(
            Data(#"{"error":{"message":"slow down","type":"rate_limit_error","code":429}}"#.utf8), from: .frame(event: nil),
            headers: GatewayHTTPHeaders(["retry-after": "30"]), wire: .openAIChat, secrets: [], now: now
        )
        #expect(frame.failure.status == 429)
        #expect(frame.retryAfter == 30)
        #expect(frame.forwardableBody == nil)
        let envelope = GatewayUpstreamRefusal.answered(
            Data(#"{"type":"error","error":{"type":"overloaded_error","message":"busy"}}"#.utf8), from: .body,
            headers: GatewayHTTPHeaders(), wire: .anthropicMessages, secrets: []
        )
        #expect(envelope.failure.status == 529)
        #expect(envelope.failure.message == "busy")
        let odd = GatewayUpstreamRefusal.answered(
            Data(#"{"answer":"maybe"}"#.utf8), from: .body, headers: GatewayHTTPHeaders(), wire: .anthropicMessages, secrets: []
        )
        #expect(odd.failure.status == 502)
        #expect(odd.failure.message.hasPrefix("The provider answered with something that is not a"))
    }
}
