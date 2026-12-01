import Foundation
import Synchronization
import Testing
@testable import Core

@Suite("The relay works on framed events: raw answers, redacted errors, acceptance apart from commitment", .serialized)
struct GatewayStreamFramingTests {
    typealias Hold = GatewayStreamHoldTests

    static let start = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_1","model":"m","usage":{"input_tokens":1,"output_tokens":0}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Half"}}


        """

    static func run(_ text: String, key: String = Hold.key, client: GatewayWireProtocol = .anthropicMessages)
        async throws -> (reply: GatewayReply, record: GatewayRequestRecord?, everything: String) {
        let upstream = try await MockUpstreamServer.start { _, _ in .stream(text) }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("echo", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await GatewayFixtures.service(
            GatewayConfiguration(providers: [provider], aliases: [Hold.alias(provider)], capturesBodies: true),
            secrets: [GatewaySecrets.reference(for: provider.id): key]
        )
        defer { service.stop() }
        let reply: GatewayReply
        if client == .anthropicMessages {
            reply = try await GatewayTestClient.send(
                service, "POST", "/v1/messages", token: service.tokens.token(for: WorkspaceID("w")), body: Hold.body.text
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
        return (reply, record, Hold.everything(record, await service.routeHealth.snapshot()) + reply.text)
    }

    @Test("a ping before an error is not an answer: the error is still a refusal")
    func pingThenError() async throws {
        let ping = "event: ping\ndata: {\"type\": \"ping\"}\n\n"
        let error = "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"api_error\",\"message\":\"Upstream service unavailable.\"}}\n\n"
        let run = try await Self.run(ping + error)
        #expect(run.reply.status == 500)
        #expect(run.reply.text.contains("Upstream service unavailable."))
        #expect(!run.reply.text.contains("event: ping"))
    }

    @Test("mixed line endings with a late CR-delimited error: the answer is relayed as sent and the error is redacted")
    func mixedEndingsLateError() async throws {
        let answer = Self.start.replacingOccurrences(of: "\n", with: "\r\n")
        let error = "event: error\rdata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"down for \(Hold.key)\"}}\r\r"
        let run = try await Self.run(answer + error)
        #expect(run.reply.status == 200)
        #expect(run.reply.text.hasPrefix(answer))
        #expect(run.reply.text.contains("down for " + GatewaySecretRedaction.mark))
        #expect(!run.everything.lowercased().contains(Hold.key.lowercased()))
    }

    @Test("an answer and an error in one chunk: the answer's bytes are identical, the error is redacted, in the capture too")
    func answerAndErrorInOneChunk() async throws {
        let error = Hold.errorFrame("overloaded_error", "overloaded for " + Hold.key)
        let run = try await Self.run(Self.start + error)
        let captured = String(decoding: run.record?.responseBody ?? Data(), as: UTF8.self)
        #expect(run.reply.text.hasPrefix(Self.start))
        #expect(captured.hasPrefix(Self.start))
        #expect(run.reply.text.contains("overloaded for " + GatewaySecretRedaction.mark))
        #expect(captured.contains("overloaded for " + GatewaySecretRedaction.mark))
        #expect(!run.everything.lowercased().contains(Hold.key.lowercased()))
    }

    @Test("a key that JSON escapes in the frame is still redacted, since redaction reads the decoded fields")
    func escapedKey() async throws {
        let key = #"Key"With/Slash-9"#
        let escaped = #"Key\"With\/Slash-9"#
        let error = "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"bad \(escaped)\"}}\n\n"
        let run = try await Self.run(Self.start + error, key: key)
        #expect(run.reply.text.hasPrefix(Self.start))
        #expect(!run.everything.contains(escaped))
        #expect(!run.everything.contains(key))
        #expect(run.reply.text.contains("bad " + GatewaySecretRedaction.mark))
    }

    @Test("a translated stream relays a heartbeat that shares a chunk with an event, as a keepalive")
    func translatedHeartbeat() async throws {
        let answer = Hold.answerText
        let run = try await Self.run(": ping\n\n" + answer, client: .openAIChat)
        #expect(run.reply.status == 200)
        #expect(run.reply.text.hasPrefix(": keepalive\n\n"))
        #expect(run.reply.text.contains(#""content":"ok""#))
    }

    @Test("crossing the hold cap commits at once, even when nothing comes after")
    func capCrossed() async throws {
        let comment = Data((": " + String(repeating: "x", count: 1_021) + "\n\n").utf8)
        let upstream = try await MockUpstreamServer.start { _, _ in
            .script { responder in
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                try await responder.send(Data((0 ..< 1_100).flatMap { _ in comment }))
                try await Task.sleep(for: .seconds(30))
            }
        }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("quiet", wire: .anthropicMessages, base: upstream.baseURL)
        let service = await Hold.service([provider], alias: Hold.alias(provider), deadline: .seconds(30))
        defer { service.stop() }

        let base = try #require(service.status.baseURL)
        var request = URLRequest(url: try #require(URL(string: base + "/v1/messages")))
        request.httpMethod = "POST"
        request.httpBody = Hold.body.data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(service.tokens.token(for: WorkspaceID("w")))", forHTTPHeaderField: "Authorization")
        let began = ContinuousClock.now
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(began.duration(to: .now) < .seconds(10))
        var received = 0
        for try await _ in bytes {
            received += 1
            if received > GatewayEmptyAnswer.holdBytes { break }
        }
        #expect(received > GatewayEmptyAnswer.holdBytes)
    }

    @Test("a corrected mode whose stream commits at the deadline and then errors teaches nothing")
    func postDeadlineErrorTeachesNothing() async throws {
        let upstream = try await MockUpstreamServer.start { request, _ in
            if GatewayJSON.parse(request.body)?["thinking"]?["type"]?.string == "enabled" {
                return .json(400, AnthropicThinkingServiceTests.refusalJSON)
            }
            return .script { responder in
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                for _ in 0 ..< 5 {
                    try await responder.send(Data(": ping\n\n".utf8))
                    try await Task.sleep(for: .milliseconds(100))
                }
                try await responder.send(Data(Hold.errorFrame("overloaded_error", "Overloaded").utf8))
                await responder.end()
            }
        }
        defer { upstream.stop() }
        let orca = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: upstream.baseURL)
        let alias = GatewayModelAlias(alias: "LLM", primary: GatewayRouteTarget(provider: orca.id, model: "LLM"))
        let service = await GatewayFixtures.service(
            GatewayConfiguration(providers: [orca], aliases: [alias]), firstEventDeadline: .milliseconds(150)
        )
        defer { service.stop() }
        var conversation = NativeConversation()
        conversation.appendUser("hi")
        var request = conversation.request(model: "LLM", system: "", tools: [], reasoning: GatewayReasoning(effort: "high", budgetTokens: 24_000))
        request.maxOutputTokens = 28_096
        let body = AnthropicMessagesCodec.encodeRequest(request, definition: nil).body

        let failure = await #expect(throws: NativeModelFailure.self) {
            _ = try await NativeUpstreamFailureTests.client(service).stream(body) { _ in }
        }
        #expect(failure?.midAnswer == true)
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        #expect(upstream.requests.count == 2)
        #expect(service.profiles.snapshot[GatewayProfileKey(provider: orca.id, model: "LLM")]?.reasoning == nil)
        #expect((await service.routeHealth.snapshot()["orca/LLM"]?.successes ?? 0) == 0)
    }

    @Test("the key sent on the attempt is the one redacted, even when the key is rotated before the provider's error")
    func rotatedKey() async throws {
        let old = "Old-Provider-Key-1111"
        let rotated = CancelFlag()
        let upstream = try await MockUpstreamServer.start { _, _ in
            .script { responder in
                try await responder.begin(status: 200, headers: .init(["content-type": "text/event-stream"]))
                try await responder.send(Data(": connected\n\n".utf8))
                while !rotated.isSet { try await Task.sleep(for: .milliseconds(20)) }
                try await responder.send(Data(Hold.errorFrame("api_error", "refused " + old).utf8))
                await responder.end()
            }
        }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("echo", wire: .anthropicMessages, base: upstream.baseURL)
        let reference = GatewaySecrets.reference(for: provider.id)
        let service = await GatewayFixtures.service(
            GatewayConfiguration(providers: [provider], aliases: [Hold.alias(provider)]), secrets: [reference: old]
        )
        defer { service.stop() }

        let client = Task {
            try await NativeUpstreamFailureTests.client(service).stream(Hold.body) { _ in }
        }
        await waitUntil("the provider has the request") { upstream.requests.count == 1 }
        try service.secrets.write(reference, "New-Provider-Key-2222")
        service.forgetKeys()
        rotated.set()
        let outcome = await client.result
        guard case .failure(let error) = outcome, let failure = error as? NativeModelFailure else {
            Issue.record("the request did not fail")
            return
        }
        #expect(failure.message == "refused " + GatewaySecretRedaction.mark)
        await waitUntil("the record has ended") { await service.telemetry.all().first?.status != nil }
        let text = Hold.everything(await service.telemetry.all().first, await service.routeHealth.snapshot())
        #expect(!text.contains(old))
    }

    @Test("a limit clamp on a corrective retry refits the budget under the new max_tokens")
    func clampRefits() async throws {
        let upstream = try await MockUpstreamServer.start { _, index in
            if index == 0 {
                return .json(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: must be at most 4096"}}"#)
            }
            return NativeUpstreamFailureTests.answer("ok")
        }
        defer { upstream.stop() }
        let provider = GatewayFixtures.provider("p", wire: .anthropicMessages, base: upstream.baseURL)
        let alias = GatewayModelAlias(alias: "h", primary: GatewayRouteTarget(provider: provider.id, model: "claude-haiku-4-5"))
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider], aliases: [alias]))
        defer { service.stop() }
        var request = AnthropicThinkingTests.request("h", effort: "high")
        request.model = "h"
        var body = AnthropicMessagesCodec.encodeRequest(request, definition: nil).body
        body = body.setting("thinking", to: .fields(["type": .string("enabled"), "budget_tokens": .integer(24_000)]))

        _ = try await NativeUpstreamFailureTests.client(service).stream(body) { _ in }
        let retried = try #require(GatewayJSON.parse(upstream.requests[1].body))
        #expect(retried["max_tokens"]?.int == 4_096)
        let budget = retried["thinking"]?["budget_tokens"]?.int ?? .max
        #expect(budget < 4_096 && budget >= AnthropicMessagesCodec.minimumThinkingBudget)
    }

    @Test("a route that refused output_config.effort is not sent it again by a budget-to-adaptive conversion")
    func refusedEffortStaysOut() {
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "claude-sonnet-5-5"))
        profile.refuse(AnthropicThinking.effortParameter, from: .learned, at: Date())
        let sent = GatewayAdaptation.apply(
            profile, to: AnthropicThinkingTests.enabledBody(model: "claude-sonnet-5-5"), wire: .anthropicMessages
        )
        #expect(sent.body["thinking"] == .fields(["type": .string("adaptive")]))
        #expect(sent.body["output_config"] == nil)
    }
}

private struct RefusesThinking: GatewayUpstream {
    static let first = #"{"type":"error","error":{"type":"invalid_request_error","message":"claude requires adaptive thinking"}}"#
    static let second = #"{"type":"error","error":{"type":"invalid_request_error","message":"adaptive thinking is not supported on this model"}}"#
    static let answer = #"{"id":"msg_1","type":"message","role":"assistant","model":"LLM","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}"#

    func send(_ request: GatewayUpstreamRequest) async throws -> GatewayUpstreamResponse {
        let body = GatewayJSON.parse(request.body)
        let (status, data): (Int, Data)
        if let type = body?["thinking"]?["type"]?.string {
            (status, data) = (400, Data((type == "enabled" ? Self.first : Self.second).utf8))
        } else if body?["stream"]?.bool == true {
            let response = GatewayCanonicalResponse(
                id: "msg_1", model: "LLM", parts: [.text("ok")], stop: .endTurn, usage: GatewayUsage(freshInput: 1, output: 1)
            )
            (status, data) = (200, NativeSSE.chunks(for: response).reduce(Data(), +))
        } else {
            (status, data) = (200, Data(Self.answer.utf8))
        }
        let headers = GatewayHTTPHeaders(["content-type": body?["stream"]?.bool == true ? "text/event-stream" : "application/json"])
        return GatewayUpstreamResponse(status: status, headers: headers, body: AsyncThrowingStream { continuation in
            continuation.yield(data)
            continuation.finish()
        })
    }
}

@Suite("The probe learns a thinking mode only from an accepted request")
struct GatewayProbeThinkingTests {
    @Test("two refusals in the reasoning step leave the previous reasoning fact as it was")
    func twoRefusalsKeepTheFact() async {
        let provider = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: "http://127.0.0.1:9")
        let book = GatewayProfileBook()
        let key = GatewayProfileKey(provider: provider.id, model: "LLM")
        let previous = GatewayReasoningControl(parameter: AnthropicThinking.budgetParameter)
        book.edit(key) { $0.set(\.reasoning, previous, from: .probed, at: Date(timeIntervalSince1970: 1)) }
        let probe = GatewayModelProbe(provider: provider, model: "LLM", apiKey: nil, upstream: RefusesThinking(), book: book)

        let report = await probe.run()

        #expect(report.results.first { $0.name == "Reasoning parameter" }?.outcome == .failed)
        #expect(book.snapshot[key]?.reasoning?.value == previous)
        #expect(book.snapshot[key]?.reasoning?.at == Date(timeIntervalSince1970: 1))
    }

    @Test("a budget correction that had to leave thinking out teaches nothing")
    func omittedBudgetTeachesNothing() {
        var profile = GatewayModelProfile(key: GatewayProfileKey(provider: GatewayProviderID("p"), model: "old"))
        let correction = GatewayCorrection(parameter: AnthropicThinking.budgetParameter, change: .thinking(.budget), message: "x")
        let sent = GatewayJSON.fields(["model": .string("old"), "max_tokens": .integer(1_000), "messages": .array([])])
        correction.learn(into: &profile, at: Date(), sent: sent)
        #expect(profile.reasoning == nil)
        let budget = sent.setting("thinking", to: .fields(["type": .string("enabled"), "budget_tokens": .integer(1_024)]))
        correction.learn(into: &profile, at: Date(), sent: budget.setting("max_tokens", to: .integer(4_000)))
        #expect(profile.reasoning?.value.parameter == AnthropicThinking.budgetParameter)
    }
}
