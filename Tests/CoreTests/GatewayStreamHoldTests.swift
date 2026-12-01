import Foundation
import Testing
@testable import Core

@Suite("A stream is held until its first event, for a few seconds at most, and its error frames carry no key", .serialized)
struct GatewayStreamHoldTests {
    static let key = "Echoed-Provider-Key-5678"

    static func errorFrame(_ type: String, _ message: String) -> String {
        "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"\(type)\",\"message\":\"\(message)\"}}\n\n"
    }

    static var body: GatewayJSON { NativeUpstreamFailureTests.body().setting("model", to: .string("m")) }

    static var answerText: String {
        guard case .events(let events) = NativeUpstreamFailureTests.answer("ok") else { return "" }
        return events.map { String(decoding: $0.encoded, as: UTF8.self) }.joined()
    }

    static func everything(_ record: GatewayRequestRecord?, _ health: [String: GatewayRouteStats]) -> String {
        guard let record else { return "" }
        let healthText = health.values.compactMap { [$0.lastFailure, $0.notice].compactMap(\.self).joined(separator: " ") }
        return ([record.failure ?? ""] + record.notes + record.hops.map(\.reason) + healthText
            + [String(decoding: record.responseBody ?? Data(), as: UTF8.self)]).joined(separator: "\n")
    }

    static func service(
        _ providers: [GatewayProvider], alias: GatewayModelAlias, deadline: Duration = GatewayService.firstEventDeadline,
        captures: Bool = false
    ) async -> GatewayService {
        let secrets = Dictionary(uniqueKeysWithValues: providers.map { (GatewaySecrets.reference(for: $0.id), key) })
        return await GatewayFixtures.service(
            GatewayConfiguration(providers: providers, aliases: [alias], capturesBodies: captures),
            secrets: secrets, firstEventDeadline: deadline
        )
    }

    static func alias(_ primary: GatewayProvider, fallback: GatewayProvider? = nil) -> GatewayModelAlias {
        GatewayModelAlias(
            alias: "m", primary: GatewayRouteTarget(provider: primary.id, model: "m"),
            fallbacks: fallback.map { [GatewayRouteTarget(provider: $0.id, model: "m")] } ?? []
        )
    }

    @Test("a first-event refusal that echoes the key is redacted everywhere, with no route left", arguments: [false, true])
    func firstEventRefusalRedacted(failsOver: Bool) async throws {
        let key = Self.key
        let echo = try await MockUpstreamServer.start { _, _ in
            .stream(": connected\n\n" + Self.errorFrame("api_error", "upstream refused key " + key))
        }
        let spare = try await MockUpstreamServer.start { _, _ in NativeUpstreamFailureTests.answer("ok") }
        defer {
            echo.stop()
            spare.stop()
        }
        let first = GatewayFixtures.provider("echo", wire: .anthropicMessages, base: echo.baseURL)
        let second = GatewayFixtures.provider("spare", wire: .anthropicMessages, base: spare.baseURL)
        let service = await Self.service([first, second], alias: Self.alias(first, fallback: failsOver ? second : nil), captures: true)
        defer { service.stop() }

        var clientText = ""
        do {
            let response = try await NativeUpstreamFailureTests.client(service).stream(Self.body) { _ in }
            #expect(failsOver)
            #expect(response.parts == [.text("ok")])
        } catch let failure as NativeModelFailure {
            #expect(!failsOver)
            #expect(failure.status == 500)
            clientText = failure.description
            #expect(clientText.contains(GatewaySecretRedaction.mark))
        }
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        let record = await service.telemetry.all().first
        let text = Self.everything(record, await service.routeHealth.snapshot()) + clientText
        #expect(!text.lowercased().contains(key.lowercased()))
        if failsOver {
            #expect(record?.hops.first?.reason == "upstream refused key " + GatewaySecretRedaction.mark)
        }
    }

    @Test("a later error frame that echoes the key is redacted in the stream and in the capture", arguments: [GatewayWireProtocol.anthropicMessages, .openAIChat])
    func laterErrorFrameRedacted(client: GatewayWireProtocol) async throws {
        let key = Self.key
        let late = """
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_1","model":"m","usage":{"input_tokens":1,"output_tokens":0}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Half"}}


            """ + Self.errorFrame("overloaded_error", "overloaded for " + key)
        let upstream = try await MockUpstreamServer.start { _, _ in .stream(late) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("echo", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await Self.service([provider], alias: Self.alias(provider), captures: true)
        defer { service.stop() }

        let reply: GatewayReply
        if client == .anthropicMessages {
            reply = try await GatewayTestClient.send(
                service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")),
                body: Self.body.text
            )
        } else {
            let body = GatewayJSON.fields([
                "model": .string("m"), "stream": .bool(true),
                "messages": .array([.fields(["role": .string("user"), "content": .string("hi")])]),
            ]).text
            reply = try await GatewayTestClient.send(
                service, "POST", "/v1/chat/completions", token: service.tokens.token(for: WorkspaceID("w")), body: body
            )
        }
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        let record = await service.telemetry.all().first
        #expect(reply.status == 200)
        #expect(reply.text.contains("Half"))
        #expect(reply.text.contains("overloaded for " + GatewaySecretRedaction.mark))
        #expect(!reply.text.lowercased().contains(key.lowercased()))
        let captured = String(decoding: record?.responseBody ?? Data(), as: UTF8.self)
        #expect(captured.contains(GatewaySecretRedaction.mark))
        #expect(!Self.everything(record, await service.routeHealth.snapshot()).lowercased().contains(key.lowercased()))
    }

    @Test("ordinary answer frames are relayed byte for byte")
    func answerFramesUntouched() async throws {
        let text = Self.answerText
        let upstream = try await MockUpstreamServer.start { _, _ in .stream(text) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("p", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await Self.service([provider], alias: Self.alias(provider))
        defer { service.stop() }
        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")),
            body: Self.body.text
        )
        #expect(reply.text == text)
    }

    @Test("a healthy stream whose first event comes after the deadline is committed at the deadline and arrives intact")
    func delayedHealthyStream() async throws {
        let text = Self.answerText
        let upstream = try await MockUpstreamServer.start { _, _ in
            .script { responder in
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                try await Task.sleep(for: .milliseconds(900))
                try await responder.send(Data(text.utf8))
                await responder.end()
            }
        }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("slow", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await Self.service([provider], alias: Self.alias(provider), deadline: .milliseconds(200))
        defer { service.stop() }

        let response = try await NativeUpstreamFailureTests.client(service).stream(Self.body) { _ in }
        #expect(response.parts == [.text("ok")])
    }

    @Test("a stream of comments only is committed at the deadline, and its heartbeats are relayed")
    func commentOnlyStream() async throws {
        let upstream = try await MockUpstreamServer.start { _, _ in
            .script { responder in
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                for _ in 0 ..< 12 {
                    try await responder.send(Data(": ping\n\n".utf8))
                    try await Task.sleep(for: .milliseconds(150))
                }
                await responder.end()
            }
        }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("quiet", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await Self.service([provider], alias: Self.alias(provider), deadline: .milliseconds(300))
        defer { service.stop() }

        let base = try #require(service.status.baseURL)
        var request = URLRequest(url: try #require(URL(string: base + "/v1/messages")))
        request.httpMethod = "POST"
        request.httpBody = Self.body.data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(service.tokens.token(for: WorkspaceID("w")))", forHTTPHeaderField: "Authorization")
        let began = ContinuousClock.now
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let headersAfter = began.duration(to: .now)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(headersAfter < .milliseconds(1_200), "the headers waited for the whole stream")
        var body = Data()
        for try await byte in bytes { body.append(byte) }
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.components(separatedBy: ": ping").count - 1 >= 6)
    }

    @Test("an error inside the hold, after a heartbeat, still moves to the fallback")
    func errorInsideHoldFailsOver() async throws {
        let refusing = try await MockUpstreamServer.start { _, _ in
            .script { responder in
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                try await responder.send(Data(": connected\n\n".utf8))
                try await Task.sleep(for: .milliseconds(300))
                try await responder.send(Data(Self.errorFrame("api_error", "Upstream service unavailable.").utf8))
                await responder.end()
            }
        }
        let spare = try await MockUpstreamServer.start { _, _ in NativeUpstreamFailureTests.answer("ok") }
        defer {
            refusing.stop()
            spare.stop()
        }
        let first = GatewayFixtures.provider("first", wire: .anthropicMessages, base: refusing.baseURL)
        let second = GatewayFixtures.provider("spare", wire: .anthropicMessages, base: spare.baseURL)
        let service = await Self.service([first, second], alias: Self.alias(first, fallback: second), deadline: .seconds(3))
        defer { service.stop() }

        let response = try await NativeUpstreamFailureTests.client(service).stream(Self.body) { _ in }
        #expect(response.parts == [.text("ok")])
        #expect(spare.requests.count == 1)
    }

    @Test("a client that goes away during the hold cancels the upstream request")
    func cancellationDuringHold() async throws {
        let stopped = CancelFlag()
        let upstream = try await MockUpstreamServer.start { _, _ in
            .script { responder in
                defer { stopped.set() }
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                while !Task.isCancelled {
                    try await responder.send(Data(": ping\n\n".utf8))
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("quiet", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await Self.service([provider], alias: Self.alias(provider), deadline: .seconds(30))
        defer { service.stop() }

        let client = Task {
            try await GatewayTestClient.send(
                service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")),
                body: Self.body.text
            )
        }
        await waitUntil("the upstream is streaming") { upstream.requests.count == 1 }
        try await Task.sleep(for: .milliseconds(300))
        client.cancel()
        await waitUntil("the upstream request is cancelled") { stopped.isSet }
        await waitUntil("the record says the client went away") { await service.telemetry.all().first?.status == 499 }
    }
}
