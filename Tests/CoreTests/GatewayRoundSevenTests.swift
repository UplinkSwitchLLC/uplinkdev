import Foundation
import Testing
@testable import Core

@Suite("Heartbeats without blank lines, trailing CRs, usage on an early break, unreadable errors", .serialized)
struct GatewayRoundSevenTests {
    typealias Hold = GatewayStreamHoldTests

    static func timed(
        client: GatewayWireProtocol, deadline: Duration, script: @escaping @Sendable (GatewayResponder) async throws -> Void,
        needle: String
    ) async throws -> (seenAfter: Duration?, total: Duration, text: String) {
        let upstream = try await MockUpstreamServer.start { _, _ in .script(script) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("slow", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await Hold.service([provider], alias: Hold.alias(provider), deadline: deadline)
        defer { service.stop() }
        let base = try #require(service.status.baseURL)
        let path = client == .anthropicMessages ? "/v1/messages" : "/v1/chat/completions"
        let body = client == .anthropicMessages
            ? Hold.body
            : GatewayJSON.fields([
                "model": .string("m"), "stream": .bool(true),
                "messages": .array([.fields(["role": .string("user"), "content": .string("hi")])]),
            ])
        var request = URLRequest(url: try #require(URL(string: base + path)))
        request.httpMethod = "POST"
        request.httpBody = body.data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(service.tokens.token(for: WorkspaceID("w")))", forHTTPHeaderField: "Authorization")
        let began = ContinuousClock.now
        let (bytes, _) = try await URLSession.shared.bytes(for: request)
        var received = Data()
        var seen: Duration?
        for try await byte in bytes {
            received.append(byte)
            if seen == nil, String(decoding: received, as: UTF8.self).contains(needle) { seen = began.duration(to: .now) }
        }
        return (seen, began.duration(to: .now), String(decoding: received, as: UTF8.self))
    }

    static let pause = Duration.milliseconds(1_500)

    @Test("a heartbeat line with no blank line after it reaches the client at once after commit, on the same protocol")
    func heartbeatAfterCommit() async throws {
        let result = try await Self.timed(client: .anthropicMessages, deadline: GatewayService.firstEventDeadline, script: { responder in
            try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
            try await responder.send(Data(GatewayStreamFramingTests.start.utf8))
            try await responder.send(Data(": ping\n".utf8))
            try await Task.sleep(for: Self.pause)
            try await responder.send(Data("\nevent: message_stop\ndata: {\"type\":\"message_stop\"}\n\n".utf8))
            await responder.end()
        }, needle: ": ping\n")
        let seen = try #require(result.seenAfter)
        #expect(seen < .milliseconds(1_200))
        #expect(result.total >= Self.pause)
    }

    @Test("a heartbeat line during the hold is sent once the deadline commits, before the next event, same protocol and translated", arguments: [GatewayWireProtocol.anthropicMessages, .openAIChat])
    func heartbeatAfterDeadline(client: GatewayWireProtocol) async throws {
        let result = try await Self.timed(client: client, deadline: .milliseconds(200), script: { responder in
            try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
            try await Task.sleep(for: .milliseconds(400))
            try await responder.send(Data(": ping\n".utf8))
            try await Task.sleep(for: Self.pause)
            try await responder.send(Data(Hold.answerText.utf8))
            await responder.end()
        }, needle: client == .anthropicMessages ? ": ping\n" : ": keepalive")
        let seen = try #require(result.seenAfter)
        #expect(seen < .milliseconds(1_400))
        #expect(result.text.contains(client == .anthropicMessages ? "ok" : #""content":"ok""#))
    }

    @Test("an event ended by a CR at the end of a read reaches the client without waiting for more bytes")
    func trailingCREvent() async throws {
        let crStart = GatewayStreamFramingTests.start.replacingOccurrences(of: "\n", with: "\r")
        let result = try await Self.timed(client: .anthropicMessages, deadline: GatewayService.firstEventDeadline, script: { responder in
            try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
            try await responder.send(Data(crStart.utf8))
            try await Task.sleep(for: Self.pause)
            try await responder.send(Data("event: message_stop\rdata: {\"type\":\"message_stop\"}\r\r".utf8))
            await responder.end()
        }, needle: "Half")
        let seen = try #require(result.seenAfter)
        #expect(seen < .milliseconds(1_200))
        #expect(result.text.hasPrefix(crStart))
    }

    @Test("a JSON refusal too deep to decode is replaced by a bounded generic error, never forwarded with a hidden key")
    func tooDeepToDecode() {
        let depth = GatewayJSON.maximumNesting + 5
        let nested = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        let payload = #"{"error":{"message":"bad \#(GatewayRefusalTests.escapedKey)","deep":"# + nested + "}}"
        let refusal = GatewayUpstreamRefusal.answered(
            Data(payload.utf8), from: .status(401), headers: GatewayHTTPHeaders(), wire: .anthropicMessages,
            secrets: [GatewayRefusalTests.slashKey]
        )
        let body = String(decoding: refusal.body ?? Data(), as: UTF8.self)
        #expect(!body.contains("Slash"))
        #expect(refusal.failure.message == GatewayUpstreamRefusal.unreadableMessage)
        #expect(refusal.failure.status == 401)
        #expect(refusal.forwardableBody != nil)
        #expect(body.count < 400)
    }

    @Test("a heartbeat-only stream leaves the probe's earlier usage fact as it was")
    func inconclusiveProbe() async {
        let provider = GatewayFixtures.provider("p", wire: .anthropicMessages, base: "http://probe.invalid")
        let book = GatewayProfileBook()
        let key = GatewayProfileKey(provider: provider.id, model: "m")
        book.edit(key) { $0.set(\.streamUsage, true, from: .probed, at: Date(timeIntervalSince1970: 1)) }
        let probe = GatewayModelProbe(provider: provider, model: "m", apiKey: nil, upstream: OnlyHeartbeats(), book: book)
        let report = await probe.run()
        #expect(book.snapshot[key]?.streamUsage?.value == true)
        #expect(book.snapshot[key]?.streamUsage?.at == Date(timeIntervalSince1970: 1))
        #expect(report.results.first { $0.name == "Usage in a stream" }?.detail.contains("still unknown") == true)
    }
}

@Suite("The protected-folder guard when Documents is itself a link", .scratchDirectory)
struct ProtectedUserFoldersLinkedRootTests {
    @Test("a link straight to the folder Documents points at is caught without spelling Documents")
    func linkedRoot() throws {
        let home = TestScratch.unique("home")
        try FileManager.default.createDirectory(atPath: home + "/Elsewhere/Vault", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home + "/.config", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/Documents", withDestinationPath: home + "/Elsewhere")
        try FileManager.default.createSymbolicLink(atPath: home + "/.config/vault", withDestinationPath: home + "/Elsewhere/Vault")
        #expect(ProtectedUserFolders.leadsInto(home + "/.config/vault", home: home))
        #expect(ProtectedUserFolders.leadsInto(home + "/Elsewhere", home: home))
        #expect(!ProtectedUserFolders.leadsInto(home + "/.config", home: home))
    }
}

private struct OnlyHeartbeats: GatewayUpstream {
    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let streams = GatewayJSON.parse(request.body)?["stream"]?.bool == true
        let text = streams
            ? ": ping\n: ping\n"
            : #"{"id":"msg_1","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}"#
        let type = streams ? "text/event-stream" : "application/json"
        return GatewayUpstreamResponse(status: 200, headers: GatewayHTTPHeaders(["content-type": type]), body: AsyncThrowingStream { continuation in
            continuation.yield(Data(text.utf8))
            continuation.finish()
        })
    }
}
