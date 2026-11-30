import Foundation
import Testing
@testable import Core

@Suite("The built-in agent through the gateway when a provider fails")
struct NativeUpstreamFailureTests {
    static let unavailable = #"{"type":"error","error":{"type":"api_error","message":"Upstream service unavailable."}}"#

    static func answer(_ text: String) -> MockReply {
        let response = GatewayCanonicalResponse(
            id: "msg_ok", model: "claude-sonnet-5-5", parts: [.text(text)], stop: .endTurn,
            usage: GatewayUsage(freshInput: 10, output: 2)
        )
        var parser = ServerSentEventParser()
        let events = NativeSSE.chunks(for: response).flatMap { parser.append($0) } + parser.finish()
        return .events(events)
    }

    static func body() -> GatewayJSON {
        var conversation = NativeConversation()
        conversation.appendUser("Reply with the single word ok.")
        var request = conversation.request(model: "claude-sonnet-5-5", system: "Be brief.", tools: [], reasoning: nil)
        request.maxOutputTokens = 1_024
        return AnthropicMessagesCodec.encodeRequest(request, definition: nil).body
    }

    static func client(_ service: GatewayService) throws -> NativeModelClient {
        let environment = try #require(service.environment(for: WorkspaceID("w1")))
        return NativeModelClient(baseURL: environment.baseURL, token: environment.token, upstream: URLSessionUpstream())
    }

    @Test("a 503 from the primary moves the built-in agent's request to the alias's fallback")
    func failsOverOnServiceUnavailable() async throws {
        let down = try await MockUpstreamServer.start { _, _ in .json(503, Self.unavailable) }
        let up = try await MockUpstreamServer.start { _, _ in Self.answer("ok") }
        defer {
            down.stop()
            up.stop()
        }
        let first = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: down.baseURL)
        let second = GatewayFixtures.provider("spare", wire: .anthropicMessages, base: up.baseURL)
        let alias = GatewayModelAlias(
            alias: "claude-sonnet-5-5",
            primary: GatewayRouteTarget(provider: first.id, model: "claude-sonnet-5-5"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "claude-sonnet-5-5")]
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [first, second], aliases: [alias]))
        defer { service.stop() }

        let response = try await Self.client(service).stream(Self.body()) { _ in }

        #expect(response.parts == [.text("ok")])
        #expect(down.requests.count == 1)
        #expect(up.requests.count == 1)
        let record = try #require(await service.telemetry.all().first)
        #expect(record.hops.map(\.status) == [503])
        #expect(record.provider == second.id)
    }

    @Test("with no route left, the failure names the provider, the status and the model before the provider's sentence")
    func namesProviderStatusAndModel() async throws {
        let down = try await MockUpstreamServer.start { _, _ in .json(503, Self.unavailable) }
        defer { down.stop() }
        let orca = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: down.baseURL)
        let alias = GatewayModelAlias(
            alias: "claude-sonnet-5-5", primary: GatewayRouteTarget(provider: orca.id, model: "claude-sonnet-5-5")
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [orca], aliases: [alias]))
        defer { service.stop() }

        let failure = await #expect(throws: NativeModelFailure.self) {
            _ = try await Self.client(service).stream(Self.body()) { _ in }
        }
        #expect(failure?.status == 503)
        #expect(failure?.upstream == "orca/claude-sonnet-5-5")
        #expect(failure?.readableMessage == "The provider orca answered 503 for claude-sonnet-5-5: Upstream service unavailable.")
    }

    static let earlyError = """
        : connected

        event: error
        data: {"type":"error","error":{"type":"api_error","message":"Upstream service unavailable."}}


        """

    @Test("a stream that opens with an error before any event is a refusal, so the alias's fallback answers")
    func earlyStreamErrorFailsOver() async throws {
        let down = try await MockUpstreamServer.start { _, _ in .stream(Self.earlyError) }
        let up = try await MockUpstreamServer.start { _, _ in Self.answer("ok") }
        defer {
            down.stop()
            up.stop()
        }
        let first = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: down.baseURL)
        let second = GatewayFixtures.provider("spare", wire: .anthropicMessages, base: up.baseURL)
        let alias = GatewayModelAlias(
            alias: "claude-sonnet-5-5",
            primary: GatewayRouteTarget(provider: first.id, model: "claude-sonnet-5-5"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "claude-sonnet-5-5")]
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [first, second], aliases: [alias]))
        defer { service.stop() }

        let response = try await Self.client(service).stream(Self.body()) { _ in }

        #expect(response.parts == [.text("ok")])
        #expect(down.requests.count == 1)
        #expect(up.requests.count == 1)
        let record = try #require(await service.telemetry.all().first)
        #expect(record.hops.map(\.status) == [500])
        #expect(record.hops.first?.reason == "Upstream service unavailable.")
    }

    @Test("an early stream error with no route left reaches the built-in agent as the provider's refusal, named")
    func earlyStreamErrorNamed() async throws {
        let down = try await MockUpstreamServer.start { _, _ in .stream(Self.earlyError) }
        defer { down.stop() }
        let orca = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: down.baseURL)
        let alias = GatewayModelAlias(
            alias: "claude-sonnet-5-5", primary: GatewayRouteTarget(provider: orca.id, model: "claude-sonnet-5-5")
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [orca], aliases: [alias]))
        defer { service.stop() }

        let failure = await #expect(throws: NativeModelFailure.self) {
            _ = try await Self.client(service).stream(Self.body()) { _ in }
        }
        #expect(failure?.readableMessage == "The provider orca answered 500 for claude-sonnet-5-5: Upstream service unavailable.")
        let health = await service.routeHealth.snapshot()
        #expect(health["orca/claude-sonnet-5-5"]?.consecutiveFailures == 1)
    }

    @Test("an error after the answer has begun is still relayed in the stream, not retried")
    func lateStreamErrorStaysInStream() async throws {
        let late = """
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_1","model":"m","usage":{"input_tokens":1,"output_tokens":0}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Half"}}

            event: error
            data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}


            """
        let down = try await MockUpstreamServer.start { _, _ in .stream(late) }
        let up = try await MockUpstreamServer.start { _, _ in Self.answer("ok") }
        defer {
            down.stop()
            up.stop()
        }
        let first = GatewayFixtures.provider("orca", wire: .anthropicMessages, base: down.baseURL)
        let second = GatewayFixtures.provider("spare", wire: .anthropicMessages, base: up.baseURL)
        let alias = GatewayModelAlias(
            alias: "claude-sonnet-5-5",
            primary: GatewayRouteTarget(provider: first.id, model: "claude-sonnet-5-5"),
            fallbacks: [GatewayRouteTarget(provider: second.id, model: "claude-sonnet-5-5")]
        )
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [first, second], aliases: [alias]))
        defer { service.stop() }

        let failure = await #expect(throws: NativeModelFailure.self) {
            _ = try await Self.client(service).stream(Self.body()) { _ in }
        }
        #expect(up.requests.isEmpty)
        #expect(failure?.readableMessage == "The provider orca stopped mid-answer for claude-sonnet-5-5: Overloaded.")
    }

    @Test("a failure the gateway itself gives, with no provider tried, keeps the gateway's own sentence")
    func gatewaySentenceStaysBare() {
        let failure = NativeModelFailure(status: 404, message: "No alias or provider model is called \"x\".")
        #expect(failure.description == "No alias or provider model is called \"x\".")
    }

    @Test("an error event in the middle of a stream says the provider stopped mid-answer")
    func midAnswerWording() {
        let failure = NativeModelFailure(
            status: 529, message: "Overloaded", upstream: "orca-chat/kimi-k3.1-pro", midAnswer: true
        )
        #expect(failure.provider == "orca-chat")
        #expect(failure.model == "kimi-k3.1-pro")
        #expect(failure.description == "The provider orca-chat stopped mid-answer for kimi-k3.1-pro: Overloaded")
    }

    @Test("a model name with a slash in it stays whole")
    func modelWithSlash() {
        let failure = NativeModelFailure(status: 502, message: "", upstream: "router/meta/llama-5")
        #expect(failure.provider == "router")
        #expect(failure.model == "meta/llama-5")
        #expect(failure.description == "The provider router answered 502 for meta/llama-5.")
    }
}
