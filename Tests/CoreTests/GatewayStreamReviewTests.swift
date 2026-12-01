import Foundation
import Testing
@testable import Core

@Suite("Error frames of any shape, pings, keepalives and the prepare step", .serialized)
struct GatewayStreamReviewTests {
    typealias Hold = GatewayStreamHoldTests
    typealias Framing = GatewayStreamFramingTests

    @Test("a late error event whose payload is plain text is a failure, redacted on the same protocol", arguments: [false, true])
    func plainTextErrorSameWire(late: Bool) async throws {
        let error = "event: error\ndata: upstream lost key \(Hold.key) mid-way\n\n"
        let run = try await Framing.run((late ? Framing.start : "") + error)
        #expect(!run.everything.lowercased().contains(Hold.key.lowercased()))
        #expect(run.reply.text.contains("upstream lost key " + GatewaySecretRedaction.mark + " mid-way"))
        #expect(run.record?.failure?.contains(GatewaySecretRedaction.mark) == true)
        if late {
            #expect(run.reply.status == 200)
            #expect(run.reply.text.hasPrefix(Framing.start))
        } else {
            #expect(run.reply.status == 500)
        }
    }

    @Test("a late plain-text error event is translated, not dropped, and carries no key")
    func plainTextErrorTranslated() async throws {
        let error = "event: error\ndata: upstream lost key \(Hold.key) mid-way\n\n"
        let run = try await Framing.run(Framing.start + error, client: .openAIChat)
        #expect(run.reply.status == 200)
        #expect(run.reply.text.contains("Half"))
        #expect(run.reply.text.contains("upstream lost key " + GatewaySecretRedaction.mark + " mid-way"))
        #expect(!run.everything.lowercased().contains(Hold.key.lowercased()))
    }

    @Test("a translated error whose type echoes the key has its type redacted too")
    func translatedTypeRedacted() async throws {
        let error = Hold.errorFrame("bad_key_" + Hold.key, "refused")
        let run = try await Framing.run(Framing.start + error, client: .openAIChat)
        #expect(run.reply.text.contains("refused"))
        #expect(!run.everything.lowercased().contains(Hold.key.lowercased()))
    }

    @Test("a comment and a data line before the same blank line: the translated stream keeps the keepalive and the event")
    func commentInsideAnEventFrame() async throws {
        let frames = Hold.answerText
        let first = try #require(frames.range(of: "\n\n"))
        let merged = ": ping\n" + frames[..<first.upperBound] + frames[first.upperBound...]
        let run = try await Framing.run(String(merged), client: .openAIChat)
        #expect(run.reply.status == 200)
        #expect(run.reply.text.hasPrefix(": keepalive\n\n"))
        #expect(run.reply.text.contains(#""content":"ok""#))
    }

    static func pingThenError(wire: GatewayWireProtocol, ping: String, error: String) async throws {
        let refusing = try await MockUpstreamServer.start { _, _ in .stream(ping + error) }
        let spare = try await MockUpstreamServer.start { _, _ in NativeUpstreamFailureTests.answer("ok") }
        defer {
            refusing.stop()
            spare.stop()
        }
        let base = wire == .openAIChat ? refusing.baseURL + "/v1" : refusing.baseURL
        let first = GatewayFixtures.provider("first", wire: wire, base: base)
        let second = GatewayFixtures.provider("spare", wire: .anthropicMessages, base: spare.baseURL)
        let service = await Hold.service([first, second], alias: Hold.alias(first, fallback: second))
        defer { service.stop() }

        let response = try await NativeUpstreamFailureTests.client(service).stream(Hold.body) { _ in }
        #expect(response.parts == [.text("ok")])
        #expect(spare.requests.count == 1)
    }

    @Test("a Chat Completions ping is not an answer, so an error after it still fails over")
    func chatPingThenError() async throws {
        try await Self.pingThenError(
            wire: .openAIChat,
            ping: "data: {\"type\":\"ping\"}\n\n",
            error: "data: {\"error\":{\"message\":\"down\",\"type\":\"server_error\",\"code\":503}}\n\n"
        )
    }

    @Test("a Gemini ping is not an answer, so an error after it still fails over")
    func geminiPingThenError() async throws {
        try await Self.pingThenError(
            wire: .gemini,
            ping: "data: {\"type\":\"ping\"}\n\n",
            error: "data: {\"error\":{\"code\":503,\"message\":\"down\",\"status\":\"UNAVAILABLE\"}}\n\n"
        )
    }

    @Test("a route that requires adaptive and has refused effort gets its corrective retry adaptive and without effort")
    func retryHonoursRefusedEffort() async throws {
        let upstream = try await MockUpstreamServer.start { request, _ in
            if GatewayJSON.parse(request.body)?["thinking"]?["type"]?.string == "enabled" {
                return .json(400, AnthropicThinkingServiceTests.refusalJSON)
            }
            return NativeUpstreamFailureTests.answer("ok")
        }
        defer { upstream.stop() }
        let orca = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: upstream.baseURL)
        let alias = GatewayModelAlias(alias: "LLM", primary: GatewayRouteTarget(provider: orca.id, model: "LLM"))
        let book = GatewayProfileBook()
        book.edit(GatewayProfileKey(provider: orca.id, model: "LLM")) {
            $0.refuse(AnthropicThinking.effortParameter, from: .learned, at: Date())
        }
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [orca], aliases: [alias]), profiles: book)
        defer { service.stop() }
        var conversation = NativeConversation()
        conversation.appendUser("hi")
        var request = conversation.request(model: "LLM", system: "", tools: [], reasoning: GatewayReasoning(effort: "high", budgetTokens: 24_000))
        request.maxOutputTokens = 28_096
        let body = AnthropicMessagesCodec.encodeRequest(request, definition: nil).body

        _ = try await NativeUpstreamFailureTests.client(service).stream(body) { _ in }
        #expect(upstream.requests.count == 2)
        let retried = try #require(GatewayJSON.parse(upstream.requests[1].body))
        #expect(retried["thinking"] == .fields(["type": .string("adaptive")]))
        #expect(retried["output_config"] == nil)
    }

    @Test("prepare converts, fits and then removes refused parameters, whatever mode a correction chose")
    func prepareOrder() {
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "claude-haiku-4-5"))
        profile.refuse(AnthropicThinking.effortParameter, from: .learned, at: Date())
        let adaptive = AnthropicThinkingTests.adaptiveBody(model: "claude-haiku-4-5", limit: 8_192)
        let kept = GatewayAdaptation.prepared(adaptive, wire: .anthropicMessages, model: "claude-haiku-4-5", profile: profile, mode: .adaptive)
        #expect(kept.body["thinking"] == .fields(["type": .string("adaptive")]))
        #expect(kept.body["output_config"] == nil)
        let table = GatewayAdaptation.prepared(adaptive, wire: .anthropicMessages, model: "claude-haiku-4-5", profile: profile)
        #expect(table.body["thinking"]?["type"]?.string == "enabled")
        #expect((table.body["thinking"]?["budget_tokens"]?.int ?? .max) < 8_192)
    }

    @Test("empty-answer retries after streams nobody accepted do not teach the pending correction")
    func emptyUnacceptedTeachesNothing() async throws {
        let upstream = try await MockUpstreamServer.start { _, index in
            if index == 0 {
                return .json(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"temperature: not supported by this model"}}"#)
            }
            return .stream(": ping\n\n")
        }
        defer { upstream.stop() }
        let orca = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: upstream.baseURL)
        let alias = GatewayModelAlias(alias: "LLM", primary: GatewayRouteTarget(provider: orca.id, model: "LLM"))
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [orca], aliases: [alias]))
        defer { service.stop() }
        let body = GatewayJSON.fields([
            "model": .string("LLM"), "max_tokens": .integer(200), "temperature": .decimal(0.5), "stream": .bool(true),
            "messages": .array([.fields(["role": .string("user"), "content": .string("hi")])]),
        ]).text

        _ = try await GatewayTestClient.send(
            service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")), body: body
        )
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        #expect(upstream.requests.count == 3)
        #expect(GatewayJSON.parse(upstream.requests[1].body)?["temperature"] == nil)
        #expect(service.profiles.snapshot[GatewayProfileKey(provider: orca.id, model: "LLM")]?.refusedParameters == nil)
        #expect((await service.routeHealth.snapshot()["orca/LLM"]?.successes ?? 0) == 0)
    }
}

@Suite("The framer and a byte order mark")
struct SSEEventFramerBOMTests {
    @Test("one leading BOM, even split across chunks, is dropped from the fields and kept in the raw bytes")
    func splitBOM() {
        var framer = SSEEventFramer()
        let bytes = Data(SSEEventFramer.byteOrderMark) + Data("event: message_start\ndata: {}\n\n".utf8)
        var frames = framer.append(bytes.prefix(1))
        frames += framer.append(bytes.dropFirst(1).prefix(1))
        frames += framer.append(bytes.dropFirst(2))
        frames += framer.finish()
        #expect(frames.count == 1)
        #expect(frames[0].event == ServerSentEvent(event: "message_start", data: "{}"))
        #expect(frames[0].raw == bytes)
    }

    @Test("a BOM after the first line is not stripped")
    func laterBOM() {
        var framer = SSEEventFramer()
        let later = Data("data: a\n\n".utf8) + Data(SSEEventFramer.byteOrderMark) + Data("data: b\n\n".utf8)
        let frames = framer.append(later) + framer.finish()
        #expect(frames.count == 2)
        #expect(frames[1].event == nil)
    }
}
