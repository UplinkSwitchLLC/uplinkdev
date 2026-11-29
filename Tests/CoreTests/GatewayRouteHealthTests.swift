import Foundation
import Synchronization
import Testing
@testable import Core

@Suite("Gateway routing by what works")
struct GatewayRouteHealthTests {
    private let utc = TimeZone(identifier: "UTC") ?? .current
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func target(_ provider: String, _ model: String) -> GatewayResolvedTarget {
        GatewayResolvedTarget(
            provider: GatewayFixtures.provider(provider, wire: .openAIChat, base: "https://\(provider).example/v1"), model: model
        )
    }

    @Test("a refusal is read as the trouble it is, and a request's own fault is no trouble at all", arguments: [
        (429, "rate_limit_error", "slow down", true, GatewayRouteTrouble.rateLimited),
        (402, "", "Payment Required", true, .outOfCredit),
        (403, "insufficient_quota", "error code: 1010", true, .outOfCredit),
        (429, "insufficient_quota", "You exceeded your current quota", true, .outOfCredit),
        (400, "billing_error", "Your credit balance is too low", true, .outOfCredit),
        (529, "overloaded_error", "Overloaded", true, .overloaded),
        (503, "", "unavailable", true, .overloaded),
        (500, "", "boom", true, .serverError),
        (504, "", "gateway timeout", true, .timeout),
        (502, "api_error", "could not be reached: The request timed out.", false, .timeout),
        (502, "api_error", "could not be reached: Could not connect to the server.", false, .unreachable),
    ])
    func classifies(status: Int, kind: String, message: String, reached: Bool, trouble: GatewayRouteTrouble) {
        let failure = GatewayUpstreamError(status: status, kind: kind, message: message)
        #expect(GatewayRouteTrouble(failure, reached: reached) == trouble)
    }

    @Test("a code that only the body carries, as qwen3.8-max sends it, still reads as out of credit")
    func codeInTheBody() {
        let body = Data(#"{"error":{"message":"error code: 1010","type":"permission_error","code":"insufficient_quota"}}"#.utf8)
        let failure = OpenAIChatCodec.decodeError(status: 403, body: body)
        #expect(GatewayRouteTrouble(failure, reached: true, body: body) == .outOfCredit)
        #expect(GatewayRouteTrouble(failure, reached: true) == nil)
    }

    @Test("a refusal that is the request's own fault does not count against the route", arguments: [400, 401, 403, 404, 422])
    func ownFault(status: Int) {
        #expect(GatewayRouteTrouble(GatewayUpstreamError(status: status, kind: "invalid_request_error", message: "bad"), reached: true) == nil)
    }

    @Test("out of credit fails over like a rate limit, a plain refusal still does not")
    func outOfCreditFailsOver() {
        #expect(GatewayRouter.shouldFailOver(GatewayUpstreamError(status: 403, kind: "insufficient_quota", message: "error code: 1010")))
        #expect(GatewayRouter.shouldFailOver(GatewayUpstreamError(status: 402, kind: "", message: "")))
        #expect(!GatewayRouter.shouldFailOver(GatewayUpstreamError(status: 403, kind: "permission_error", message: "no")))
    }

    @Test("retry-after is read in seconds, in milliseconds and as a date")
    func readsRetryAfter() {
        #expect(GatewayRouteHealth.retryAfter(GatewayHTTPHeaders(["retry-after": "30"]), now: start) == 30)
        #expect(GatewayRouteHealth.retryAfter(GatewayHTTPHeaders(["retry-after-ms": "1500"]), now: start) == 1.5)
        #expect(GatewayRouteHealth.retryAfter(GatewayHTTPHeaders(["Retry-After": "Fri, 15 Jan 2027 08:00:30 GMT"]),
                                              now: start) == 30)
        #expect(GatewayRouteHealth.retryAfter(GatewayHTTPHeaders([:]), now: start) == nil)
    }

    @Test("a route told to wait is tried after the healthy ones until its wait ends, and the note says until when")
    func coolsDownOnRetryAfter() async {
        let health = GatewayRouteHealth(timeZone: utc)
        let first = target("openrouter", "x")
        let second = target("local", "y")
        let notice = await health.recordFailure(first.label, trouble: .rateLimited, message: "slow down", retryAfter: 120, at: start)
        #expect(notice == "openrouter/x is rate limited until 08:02; the gateway uses the next route meanwhile.")
        let cooling = await health.order([first, second], at: start.addingTimeInterval(60))
        #expect(cooling.targets == [second, first])
        #expect(cooling.notes == ["openrouter/x put after the healthy routes: rate limited until 08:02."])
        let later = await health.order([first, second], at: start.addingTimeInterval(121))
        #expect(later.targets == [first, second])
        #expect(later.notes.isEmpty)
    }

    @Test("one 429 without a wait does not move a route, three in a row do")
    func repeatedFailures() async {
        let health = GatewayRouteHealth(timeZone: utc)
        let first = target("a", "m")
        let second = target("b", "m")
        let once = await health.recordFailure(first.label, trouble: .rateLimited, message: "x", retryAfter: nil, at: start)
        #expect(once == nil)
        #expect(await health.order([first, second], at: start).targets == [first, second])
        await health.recordFailure(first.label, trouble: .serverError, message: "x", retryAfter: nil, at: start)
        let third = await health.recordFailure(first.label, trouble: .serverError, message: "x", retryAfter: nil, at: start)
        #expect(third != nil)
        #expect(await health.order([first, second], at: start.addingTimeInterval(30)).targets == [second, first])
        let stats = await health.snapshot()[first.label]
        #expect(stats?.failures(of: .rateLimited) == 1)
        #expect(stats?.failures(of: .serverError) == 2)
    }

    @Test("out of credit waits a quarter of an hour, and an answer from the route ends any wait")
    func creditAndRecovery() async {
        let health = GatewayRouteHealth(timeZone: utc)
        let first = target("a", "m")
        let second = target("b", "m")
        await health.recordFailure(first.label, trouble: .outOfCredit, message: "pay", retryAfter: nil, at: start)
        #expect(await health.order([first, second], at: start.addingTimeInterval(14 * 60)).targets == [second, first])
        await health.recordSuccess(first.label, firstByte: 0.8)
        await health.recordSuccess(first.label, firstByte: 0.4)
        #expect(await health.order([first, second], at: start.addingTimeInterval(60)).targets == [first, second])
        let stats = await health.snapshot()[first.label]
        #expect(stats?.successes == 2)
        #expect(abs((stats?.firstByteSeconds ?? 0) - 0.68) < 0.0001)
        #expect(stats?.notice == nil)
    }

    @Test("an answer to a request sent before a newer failure counts, but does not end that failure's wait")
    func olderSuccessKeepsNewerCoolDown() async {
        let health = GatewayRouteHealth(timeZone: utc)
        let first = target("a", "m")
        let second = target("b", "m")
        let before = await health.generation(first.label)
        await health.recordFailure(first.label, trouble: .rateLimited, message: "x", retryAfter: 300, at: start)
        await health.recordSuccess(first.label, firstByte: 2, since: before)
        #expect(await health.order([first, second], at: start.addingTimeInterval(10)).targets == [second, first])
        #expect(await health.snapshot()[first.label]?.successes == 1)
        let after = await health.generation(first.label)
        await health.recordSuccess(first.label, firstByte: 2, since: after)
        #expect(await health.order([first, second], at: start.addingTimeInterval(10)).targets == [first, second])
    }

    @Test("a single route is never reordered, and when every route is waiting the order stays as configured")
    func nothingBetterToTry() async {
        let health = GatewayRouteHealth(timeZone: utc)
        let first = target("a", "m")
        let second = target("b", "m")
        for label in [first.label, second.label] {
            await health.recordFailure(label, trouble: .outOfCredit, message: "pay", retryAfter: nil, at: start)
        }
        #expect(await health.order([first], at: start).targets == [first])
        let both = await health.order([first, second], at: start)
        #expect(both.targets == [first, second])
        #expect(both.notes.isEmpty)
    }

    @Test("the summary is written once for a burst, after the delay, and survives a round trip")
    func persistsASummary() async throws {
        let writes = WrittenSummaries()
        let health = GatewayRouteHealth(timeZone: utc, persistAfter: .milliseconds(50)) { routes in
            writes.list.withLock { $0.append(routes) }
        }
        await health.recordSuccess("a/m", firstByte: 1)
        await health.recordFailure("b/m", trouble: .rateLimited, message: "x", retryAfter: 30, at: start)
        await health.markWritesToolCallsAsText("b/m")
        #expect(writes.list.withLock { $0.count } == 0)
        await waitUntil("the summary was written", within: .seconds(5)) { writes.list.withLock { $0.count } == 1 }
        let written = try #require(writes.list.withLock { $0.first })
        let round = GatewayRouteHealth.decode(GatewayRouteHealth.encode(written))
        #expect(round == written)
        #expect(round["b/m"]?.writesToolCallsAsText == true)
        #expect(round["b/m"]?.coolingUntil == start.addingTimeInterval(30))
    }

    @Test("the Wire tab lists the routes in trouble, waiting ones first, and leaves quiet ones out")
    func inspectorLines() async {
        let health = GatewayRouteHealth(timeZone: utc)
        await health.recordSuccess("quiet/m", firstByte: 0.2)
        await health.recordSuccess("flaky/m", firstByte: 1.3)
        await health.recordFailure("flaky/m", trouble: .serverError, message: "x", retryAfter: nil, at: start)
        await health.recordFailure("openrouter/x", trouble: .rateLimited, message: "x", retryAfter: 120, at: start)
        await health.markWritesToolCallsAsText("qwen/coder")
        let lines = WireInspectorRow.health(await health.snapshot(), now: start, timeZone: utc)
        #expect(lines == [
            "openrouter/x: rate limited until 08:02 \u{00B7} 0 answered, 1 rate limited",
            "flaky/m: 1 answered, 1 failing \u{00B7} first byte 1.3 s",
            "qwen/coder: 0 answered \u{00B7} tool calls written as text are repaired",
        ])
    }
}

private final class WrittenSummaries: Sendable {
    let list = Mutex<[[String: GatewayRouteStats]]>([])
}
