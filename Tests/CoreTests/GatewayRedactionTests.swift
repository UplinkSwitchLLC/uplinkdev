import Foundation
import Testing
@testable import Core

private struct StreamBreaks: GatewayUpstream {
    struct Broke: Error, LocalizedError {
        let errorDescription: String?
    }

    let key: String

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let key = key
        let first = Data("data: {\"id\":\"c\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"hi\"}}]}\n\n".utf8)
        let headers = GatewayHTTPHeaders(["content-type": "text/event-stream"])
        return GatewayUpstreamResponse(status: 200, headers: headers, body: AsyncThrowingStream { continuation in
            continuation.yield(first)
            continuation.finish(throwing: Broke(errorDescription: key.lowercased() + " was rejected mid-stream"))
        })
    }
}

@Suite("Upstream text in the telemetry ring and the wire inspector carries no key", .serialized)
struct GatewayRedactionTests {
    private let key = "Echoed-Provider-Key-1234"

    private func everything(_ record: GatewayRequestRecord?) -> String {
        guard let record else { return "" }
        return ([record.failure ?? ""] + record.notes + record.hops.map(\.reason)).joined(separator: "\n")
    }

    @Test func aProviderThatEchoesTheKeyInA4xxBodyLeavesNoTraceOfIt() async throws {
        let key = key
        let echo = try await MockUpstreamServer.start { request, _ in
            let sent = request.headers["authorization"] ?? ""
            return .json(401, #"{"error":{"message":"bad credential "# + sent + " " + key.uppercased() + #"","type":"auth"}}"#)
        }
        defer { echo.stop() }
        let provider = GatewayFixtures.provider("echo", wire: .openAIChat, base: echo.baseURL + "/v1")
        let service = await GatewayFixtures.service(
            GatewayConfiguration(providers: [provider]), secrets: [GatewaySecrets.reference(for: provider.id): key]
        )
        defer { service.stop() }

        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: service.tokens.token(for: WorkspaceID("w")),
            body: GatewayFixtures.chat(model: "echo/m", user: "hi")
        )

        let record = await service.telemetry.all().first
        let text = everything(record) + String(decoding: reply.body, as: UTF8.self)
        #expect(reply.status == 401)
        #expect(record?.status == 401)
        #expect(!text.lowercased().contains(key.lowercased()))
        #expect(text.contains(GatewaySecretRedaction.mark))
    }

    @Test func aStreamThatBreaksWithTheKeyInItsErrorLeavesNoTraceOfIt() async throws {
        let provider = GatewayFixtures.provider("broken", wire: .openAIChat, base: "http://127.0.0.1:9/v1")
        let service = GatewayService(
            configuration: GatewayConfiguration(port: 0, providers: [provider], capturesBodies: true),
            secrets: .inMemory([GatewaySecrets.reference(for: provider.id): key]),
            tokens: GatewayTokens(ownerToken: "udgw-owner"),
            upstream: StreamBreaks(key: key)
        )
        await service.start()
        defer { service.stop() }
        let body = GatewayJSON.fields([
            "model": .string("broken/m"), "stream": .bool(true),
            "messages": .array([.fields(["role": .string("user"), "content": .string("hi")])]),
        ]).text

        let reply = try await GatewayTestClient.send(
            service, "POST", "/v1/chat/completions", token: service.tokens.token(for: WorkspaceID("w")), body: body
        )
        await waitUntil("the record has ended") { await service.telemetry.all().first?.failure != nil }

        let record = await service.telemetry.all().first
        let captured = String(decoding: record?.responseBody ?? Data(), as: UTF8.self)
        let text = everything(record) + captured + reply.text
        #expect(reply.status == 200)
        #expect(reply.headers["content-type"] == "text/event-stream")
        #expect(reply.text.contains(#""content":"hi""#))
        #expect(captured.contains(#""content":"hi""#))
        #expect(record?.status == 502)
        #expect(record?.failure == "broken stopped mid-answer: " + GatewaySecretRedaction.mark + " was rejected mid-stream.")
        #expect(!text.lowercased().contains(key.lowercased()))
    }
}
