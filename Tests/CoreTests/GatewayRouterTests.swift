import Foundation
import Testing
@testable import Core

@Suite("Gateway routing, pins, budgets and tokens", .tags(.agentProtocol))
struct GatewayRouterTests {
    private let lab = GatewayProvider(
        id: GatewayProviderID("lab"), displayName: "Lab", wire: .openAIChat, baseURL: "http://127.0.0.1:8080/v1",
        models: [GatewayModelDefinition(model: "local-27b", maxOutputTokens: 4_000, inputPrice: 1, outputPrice: 2)],
        discovered: ["tiny", "local-27b"]
    )
    private let cloud = GatewayProvider(
        id: GatewayProviderID("cloud"), displayName: "Cloud", wire: .anthropicMessages, baseURL: "https://api.example.com",
        models: [GatewayModelDefinition(model: "frontier", maxOutputTokens: 64_000, inputPrice: 15, outputPrice: 75)]
    )

    private var configuration: GatewayConfiguration {
        GatewayConfiguration(providers: [lab, cloud], aliases: [
            GatewayModelAlias(
                alias: "fast",
                primary: GatewayRouteTarget(provider: lab.id, model: "local-27b", reasoningEffort: "low"),
                fallbacks: [GatewayRouteTarget(provider: cloud.id, model: "frontier")]
            ),
            GatewayModelAlias(alias: "tiny", primary: GatewayRouteTarget(provider: cloud.id, model: "frontier"), failsOver: false),
        ])
    }

    @Test("an alias wins over a provider's model of the same name, and carries its effort and fallbacks")
    func aliasFirst() throws {
        let route = try #require(GatewayRouter.resolve("fast", in: configuration))
        #expect(route.targets.map(\.label) == ["lab/local-27b", "cloud/frontier"])
        #expect(route.targets.first?.reasoningEffort == "low")
        #expect(route.failsOver)
        #expect(GatewayRouter.resolve("tiny", in: configuration)?.targets.map(\.label) == ["cloud/frontier"])
    }

    @Test("provider/model addresses a provider directly, with any model name the provider accepts")
    func directAddress() throws {
        let route = try #require(GatewayRouter.resolve("lab/org/model:free", in: configuration))
        #expect(route.alias == nil)
        #expect(route.targets.first?.model == "org/model:free")
        #expect(route.failsOver == false)
    }

    @Test("a bare model name finds the provider that lists it, and nothing else is guessed")
    func bareModel() {
        #expect(GatewayRouter.resolve("local-27b", in: configuration)?.targets.map(\.label) == ["lab/local-27b"])
        #expect(GatewayRouter.resolve("frontier", in: configuration)?.targets.map(\.label) == ["cloud/frontier"])
        #expect(GatewayRouter.resolve("nobody-has-this", in: configuration) == nil)
        #expect(GatewayRouter.resolve("  ", in: configuration) == nil)
        #expect(GatewayRouter.resolve("ghost/model", in: configuration) == nil)
    }

    @Test("a disabled provider is not a route, and an alias with no live route does not resolve")
    func disabledProviders() {
        var off = configuration
        off.providers[0].isEnabled = false
        #expect(GatewayRouter.resolve("fast", in: off)?.targets.map(\.label) == ["cloud/frontier"])
        #expect(GatewayRouter.resolve("lab/local-27b", in: off) == nil)
        off.providers[1].isEnabled = false
        #expect(GatewayRouter.resolve("fast", in: off) == nil)
    }

    @Test("the model list is the aliases, then every provider model under its provider")
    func modelNames() {
        #expect(GatewayRouter.modelNames(in: configuration) == [
            "fast", "tiny", "lab/local-27b", "lab/tiny", "cloud/frontier",
        ])
    }

    @Test("only a rate limit, a timeout or a server fault moves to the next provider", arguments: [
        (429, true), (408, true), (500, true), (502, true), (503, true), (529, true),
        (400, false), (401, false), (402, false), (403, false), (404, false), (422, false), (200, false),
    ])
    func failoverStatuses(status: Int, moves: Bool) {
        #expect(GatewayRouter.shouldFailOver(status: status) == moves)
    }

    @Test("a pinned conversation tries its provider first and keeps the rest in order")
    func pinOrders() throws {
        let route = try #require(GatewayRouter.resolve("fast", in: configuration))
        let pinned = GatewayRouteTarget(provider: cloud.id, model: "frontier")
        let plan = GatewayRouter.plan(route, pinned: pinned, bodyBytes: 400, maxOutputTokens: nil)
        #expect(plan.targets.map(\.label) == ["cloud/frontier", "lab/local-27b"])
        let stale = GatewayRouteTarget(provider: GatewayProviderID("gone"), model: "x")
        #expect(GatewayRouter.plan(route, pinned: stale, bodyBytes: 400, maxOutputTokens: nil).targets.map(\.label)
            == ["lab/local-27b", "cloud/frontier"])
    }

    @Test("an alias that does not fail over has one target however many it lists")
    func noFailoverMeansOneTarget() throws {
        var single = configuration
        single.aliases[0].failsOver = false
        let route = try #require(GatewayRouter.resolve("fast", in: single))
        #expect(GatewayRouter.plan(route, pinned: nil, bodyBytes: 400, maxOutputTokens: nil).targets.map(\.label) == ["lab/local-27b"])
    }

    @Test("the cost guard drops a fallback whose worst case is over it, never the primary, and says why")
    func costGuard() throws {
        var guarded = configuration
        guarded.aliases[0].maxRequestCost = 1
        let route = try #require(GatewayRouter.resolve("fast", in: guarded))
        let plan = GatewayRouter.plan(route, pinned: nil, bodyBytes: 4_000, maxOutputTokens: nil)
        #expect(plan.targets.map(\.label) == ["lab/local-27b"])
        #expect(plan.skipped.count == 1)
        #expect(plan.skipped.first?.contains("cloud/frontier") == true)

        let small = GatewayRouter.plan(route, pinned: nil, bodyBytes: 4_000, maxOutputTokens: 1_000)
        #expect(small.targets.map(\.label) == ["lab/local-27b", "cloud/frontier"])
        #expect(small.skipped.isEmpty)
    }

    @Test("the estimate is the request's bytes over four in, and the output ceiling out")
    func estimate() throws {
        let target = try #require(GatewayRouter.resolve("cloud/frontier", in: configuration)?.targets.first)
        let cost = try #require(GatewayRouter.estimatedCost(of: target, bodyBytes: 4_000_000, maxOutputTokens: 1_000_000))
        #expect(abs(cost - (15 + 75)) < 1e-9)
        let unpriced = try #require(GatewayRouter.resolve("lab/tiny", in: configuration)?.targets.first)
        #expect(GatewayRouter.estimatedCost(of: unpriced, bodyBytes: 100, maxOutputTokens: 10) == nil)
    }

    @Test("a known Claude or OpenAI model is priced from the app's own table when the provider gives no price")
    func builtInPrices() throws {
        let relay = GatewayProvider(id: GatewayProviderID("relay"), displayName: "", wire: .anthropicMessages, baseURL: "https://relay.example")
        let target = GatewayResolvedTarget(provider: relay, model: "claude-opus-5-5")
        #expect(target.price == ModelPrices.pricing(for: "claude-opus-5-5", provider: .claudeCode)?.base)
    }

    @Test("a conversation keeps its key from turn to turn, whatever is appended and wherever the cache marker moves")
    func conversationKeyIsStable() throws {
        let caller = GatewayCaller.workspace(WorkspaceID("w1"))
        let first = try #require(GatewayJSON.parse(#"""
            {"model":"fast","system":[{"type":"text","text":"be brief","cache_control":{"type":"ephemeral"}}],
             "messages":[{"role":"user","content":[{"type":"text","text":"open a.txt","cache_control":{"type":"ephemeral"}}]}]}
            """#))
        let later = try #require(GatewayJSON.parse(#"""
            {"model":"fast","system":[{"type":"text","text":"be brief"}],
             "messages":[{"role":"user","content":[{"type":"text","text":"open a.txt"}]},
                         {"role":"assistant","content":"done"},{"role":"user","content":"now b.txt"}]}
            """#))
        let other = try #require(GatewayJSON.parse(#"{"model":"fast","messages":[{"role":"user","content":"something else"}]}"#))
        let key = GatewayRouter.conversationKey(caller: caller, alias: "fast", body: first)
        #expect(key == GatewayRouter.conversationKey(caller: caller, alias: "fast", body: later))
        #expect(key != GatewayRouter.conversationKey(caller: caller, alias: "fast", body: other))
        #expect(key != GatewayRouter.conversationKey(caller: .workspace(WorkspaceID("w2")), alias: "fast", body: first))
        #expect(key != GatewayRouter.conversationKey(caller: caller, alias: "slow", body: first))
        #expect(key.count == 32)
    }

    @Test("the Responses shapes key a conversation too: instructions and the first input")
    func conversationKeyReadsResponses() throws {
        let caller = GatewayCaller.owner
        let body = try #require(GatewayJSON.parse(#"{"model":"fast","instructions":"be brief","input":[{"role":"user","content":[{"type":"input_text","text":"hi"}]}]}"#))
        let grown = try #require(GatewayJSON.parse(#"{"model":"fast","instructions":"be brief","input":[{"role":"user","content":[{"type":"input_text","text":"hi"}]},{"type":"function_call","call_id":"c","name":"n","arguments":"{}"}]}"#))
        #expect(GatewayRouter.conversationKey(caller: caller, alias: "fast", body: body)
            == GatewayRouter.conversationKey(caller: caller, alias: "fast", body: grown))
    }

    @Test("pins are remembered, replaced, and bounded")
    func pins() {
        let pins = GatewayPins()
        let target = GatewayRouteTarget(provider: lab.id, model: "local-27b")
        #expect(pins.pin(for: "a") == nil)
        pins.set(target, for: "a")
        pins.set(GatewayRouteTarget(provider: cloud.id, model: "frontier"), for: "a")
        #expect(pins.pin(for: "a")?.provider == cloud.id)
        #expect(pins.count == 1)
        for index in 0 ... GatewayPins.capacity { pins.set(target, for: "k\(index)") }
        #expect(pins.count == GatewayPins.capacity)
        #expect(pins.pin(for: "a") == nil)
        pins.clear()
        #expect(pins.count == 0)
    }

    @Test("the ledger adds per workspace and per day, ignores nothing spent, and forgets old days")
    func ledger() {
        var ledger = GatewayBudgetLedger()
        ledger.add(0.25, to: "w1", on: "2026-11-28")
        ledger.add(0.5, to: "w1", on: "2026-11-28")
        ledger.add(1, to: "w2", on: "2026-11-28")
        ledger.add(0, to: "w3", on: "2026-11-28")
        ledger.add(9, to: "w1", on: "2026-11-27")
        #expect(ledger.spent(by: "w1", on: "2026-11-28") == 0.75)
        #expect(ledger.spent(on: "2026-11-28") == 1.75)
        #expect(ledger.spent(by: "w3", on: "2026-11-28") == 0)
        #expect(GatewayBudgetLedger.decode(ledger.encoded()) == ledger)
        #expect(GatewayBudgetLedger.decode("not json") == GatewayBudgetLedger())
        for day in 1 ... 60 { ledger.add(1, to: "w", on: String(format: "2027-%02d-%02d", (day - 1) / 28 + 1, (day - 1) % 28 + 1)) }
        #expect(ledger.days.count == GatewayBudgetLedger.keptDays)
        #expect(ledger.days["2026-11-27"] == nil)
    }

    @Test("the day is the owner's calendar day")
    func ledgerDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let lateEvening = try #require(ISO8601DateFormatter().date(from: "2026-11-28T03:30:00Z"))
        #expect(GatewayBudgetLedger.day(of: lateEvening, calendar: calendar) == "2026-11-27")
    }

    @Test("the breaker opens at the limit: the workspace's own first, then everybody's, and the owner's token only by the global one")
    func verdicts() {
        var ledger = GatewayBudgetLedger()
        ledger.add(2, to: "w1", on: "d")
        ledger.add(1, to: "w2", on: "d")
        let w1 = GatewayCaller.workspace(WorkspaceID("w1"))
        let w2 = GatewayCaller.workspace(WorkspaceID("w2"))
        #expect(GatewayBudget.verdict(for: w1, limits: .init(), ledger: ledger, day: "d") == .allowed)
        #expect(GatewayBudget.verdict(for: w1, limits: .init(workspaceDaily: 2), ledger: ledger, day: "d")
            == .workspaceExhausted(spent: 2, limit: 2))
        #expect(GatewayBudget.verdict(for: w2, limits: .init(workspaceDaily: 2), ledger: ledger, day: "d") == .allowed)
        #expect(GatewayBudget.verdict(for: w2, limits: .init(globalDaily: 3, workspaceDaily: 2), ledger: ledger, day: "d")
            == .globalExhausted(spent: 3, limit: 3))
        #expect(GatewayBudget.verdict(for: .owner, limits: .init(workspaceDaily: 0.01), ledger: ledger, day: "d") == .allowed)
        #expect(GatewayBudget.verdict(for: w1, limits: .init(workspaceDaily: 2), ledger: ledger, day: "tomorrow") == .allowed)
        #expect(GatewayBudget.verdict(for: w1, limits: .init(globalDaily: 0, workspaceDaily: 0), ledger: ledger, day: "d") == .allowed)
        #expect(GatewayBudgetVerdict.workspaceExhausted(spent: 2, limit: 2).sentence.contains("$2.00"))
        #expect(GatewayBudget.dollars(0.0042) == "$0.0042")
    }

    @Test("spend is persisted through the closure it was given, and a flush writes what is not yet saved")
    func spendPersists() async {
        let saved = SavedLedgers()
        let spend = GatewaySpend(persistAfter: .seconds(60), persist: { await saved.add($0) })
        await spend.charge(0.5, to: .workspace(WorkspaceID("w1")), day: "d")
        await spend.charge(0, to: .workspace(WorkspaceID("w1")), day: "d")
        await spend.charge(0.25, to: .owner, day: "d")
        #expect(await saved.all.isEmpty)
        #expect(await spend.hasUnsavedSpend)
        await spend.flush()
        let snapshot = await spend.snapshot()
        #expect(await saved.all == [snapshot])
        #expect(await spend.hasUnsavedSpend == false)
        await spend.flush()
        #expect(await saved.all.count == 1)
        #expect(await spend.snapshot().spent(on: "d") == 0.75)
        #expect(await spend.snapshot().spent(by: GatewayBudgetLedger.ownerKey, on: "d") == 0.25)
    }

    @Test("a burst of charged requests is one settings write, not one per request, and the write holds all of them")
    func spendWritesCoalesce() async {
        let saved = SavedLedgers()
        let spend = GatewaySpend(persistAfter: .milliseconds(100), persist: { await saved.add($0) })
        for index in 0 ..< 400 {
            await spend.charge(0.01, to: .workspace(WorkspaceID("w\(index % 8)")), day: "d")
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while await saved.all.isEmpty, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        try? await Task.sleep(for: .milliseconds(300))
        let writes = await saved.all
        let snapshot = await spend.snapshot()
        #expect(writes.count == 1)
        #expect(writes.last == snapshot)
        #expect(abs((writes.last?.spent(on: "d") ?? 0) - 4) < 1e-9)
    }

    @Test("a workspace token names its workspace, is stable until revoked, and no two are alike")
    func tokens() {
        let tokens = GatewayTokens(ownerToken: "udgw-owner")
        let one = tokens.token(for: WorkspaceID("w1"))
        #expect(one.hasPrefix(GatewayTokens.prefix))
        #expect(one == tokens.token(for: WorkspaceID("w1")))
        #expect(one != tokens.token(for: WorkspaceID("w2")))
        #expect(tokens.caller(for: one) == .workspace(WorkspaceID("w1")))
        #expect(tokens.caller(for: "udgw-owner") == .owner)
        #expect(tokens.caller(for: "udgw-owne") == nil)
        #expect(tokens.caller(for: "") == nil)
        #expect(tokens.caller(for: nil) == nil)
        tokens.revoke(WorkspaceID("w1"))
        #expect(tokens.caller(for: one) == nil)
        #expect(tokens.token(for: WorkspaceID("w1")) != one)
        #expect(Set((0 ..< 200).map { _ in GatewayTokens.mint() }).count == 200)
        #expect(GatewayTokens.mint().count >= 40)
    }

    @Test("the owner token is minted once and then read back from the keychain")
    func ownerTokenIsKept() {
        let secrets = GatewaySecrets.inMemory()
        let first = GatewayTokens.ownerToken(in: secrets)
        #expect(first == GatewayTokens.ownerToken(in: secrets))
        #expect(secrets.read(GatewayTokens.ownerReference) == first)
    }

    @Test("the in-memory secret store reads, replaces and deletes, and says whether a reference holds a key")
    func secrets() throws {
        let secrets = GatewaySecrets.inMemory(["provider.lab": "sk-1"])
        #expect(secrets.has("provider.lab"))
        #expect(secrets.has("provider.none") == false)
        #expect(secrets.has(nil) == false)
        try secrets.write("provider.lab", "sk-2")
        #expect(secrets.read("provider.lab") == "sk-2")
        try secrets.delete("provider.lab")
        #expect(secrets.read("provider.lab") == nil)
        #expect(GatewaySecrets.reference(for: GatewayProviderID("lab")) == "provider.lab")
    }

    @Test("telemetry is a ring: it keeps the newest, filters by workspace, and sums what the inspector shows")
    func telemetry() async {
        let telemetry = GatewayTelemetry(limit: 3, capturesBodies: true)
        let w1 = GatewayCaller.workspace(WorkspaceID("w1"))
        var ids: [GatewayRequestID] = []
        for index in 0 ..< 5 {
            let record = GatewayRequestRecord(
                caller: index == 4 ? .owner : w1, clientWire: .openAIChat, path: "/v1/chat/completions",
                requestedModel: "fast", isStreaming: true
            )
            ids.append(record.id)
            await telemetry.begin(record, body: Data("{}".utf8))
        }
        #expect(await telemetry.all().map(\.id) == Array(ids.suffix(3)))
        #expect(await telemetry.records(for: WorkspaceID("w1")).count == 2)
        #expect(await telemetry.hasTraffic(for: WorkspaceID("w9")) == false)

        await telemetry.update(ids[3]) { record in
            record.status = 200
            record.duration = 3
            record.firstTokenAfter = 1
            record.usage = GatewayUsage(freshInput: 600, cacheRead: 400, output: 100)
            record.cost = 0.02
        }
        await telemetry.update(ids[2]) { record in
            record.status = 429
            record.duration = 0.1
            record.failure = "slow down"
        }
        let finished = await telemetry.record(ids[3])
        #expect(finished?.tokensPerSecond == 50)
        #expect(finished?.cacheHitRate == 0.4)
        #expect(finished?.isFinished == true)
        let traffic = GatewayTraffic(await telemetry.records(for: WorkspaceID("w1")))
        #expect(traffic.requests == 2)
        #expect(traffic.failures == 1)
        #expect(traffic.cost == 0.02)
        #expect(traffic.cacheHitRate == 0.4)
        #expect(traffic.meanFirstToken == 1)

        await telemetry.configure(limit: 3, capturesBodies: false)
        #expect(await telemetry.all().allSatisfy { $0.requestBody == nil })
        await telemetry.clear(workspace: WorkspaceID("w1"))
        #expect(await telemetry.all().map(\.caller) == [.owner])
    }

    @Test("a body past the inspector's limit is cut and says so")
    func bodyCap() {
        let big = Data(repeating: 0x61, count: GatewayTelemetry.bodyLimit + 10)
        let kept = GatewayTelemetry.capped(big)
        #expect(kept.count < big.count + 200)
        #expect(String(decoding: kept.suffix(120), as: UTF8.self).contains("cut by the wire inspector"))
        #expect(GatewayTelemetry.capped(Data("small".utf8)) == Data("small".utf8))
    }

    @Test("an alias's effort is written where each protocol reads it, without disturbing the rest of the body")
    func effortInjection() throws {
        let chat = try #require(GatewayJSON.parse(#"{"model":"m","messages":[]}"#))
        #expect(GatewayCodecs.applying(effort: "high", to: chat, wire: .openAIChat).text
            == #"{"model":"m","messages":[],"reasoning_effort":"high"}"#)
        let responses = try #require(GatewayJSON.parse(#"{"model":"m","reasoning":{"summary":"auto"},"input":[]}"#))
        #expect(GatewayCodecs.applying(effort: "low", to: responses, wire: .openAIResponses).text
            == #"{"model":"m","reasoning":{"summary":"auto","effort":"low"},"input":[]}"#)
        let anthropic = try #require(GatewayJSON.parse(#"{"model":"m","max_tokens":1}"#))
        #expect(GatewayCodecs.applying(effort: "max", to: anthropic, wire: .anthropicMessages).text
            == #"{"model":"m","max_tokens":1,"output_config":{"effort":"max"}}"#)
    }

    @Test("model discovery reads each provider's list shape")
    func discoveryShapes() throws {
        let openAI = try #require(GatewayJSON.parse(#"{"object":"list","data":[{"id":"b"},{"id":"a"},{"id":"b"}]}"#))
        #expect(GatewayModelDiscovery.names(in: openAI, wire: .openAIChat) == ["b", "a"])
        let gemini = try #require(GatewayJSON.parse(#"{"models":[{"name":"models/gemini-3-pro"},{"name":"models/gemini-3-flash"}]}"#))
        #expect(GatewayModelDiscovery.names(in: gemini, wire: .gemini) == ["gemini-3-pro", "gemini-3-flash"])
        let bare = try #require(GatewayJSON.parse(#"["x","y"]"#))
        #expect(GatewayModelDiscovery.names(in: bare, wire: .openAIChat) == ["x", "y"])
        let wrong = try #require(GatewayJSON.parse(#"{"message":"no"}"#))
        #expect(GatewayModelDiscovery.names(in: wrong, wire: .openAIChat) == nil)
    }

    @Test("a system entry inside messages, which current Claude Code sends, joins the system prompt when it leads and stays in place when it does not")
    func anthropicSystemRoleInMessages() throws {
        let body = try #require(GatewayJSON.parse(#"""
            {"model":"m","max_tokens":10,"system":"base","messages":[
              {"role":"system","content":"lead"},
              {"role":"user","content":"hi"},
              {"role":"system","content":[{"type":"text","text":"reminder","cache_control":{"type":"ephemeral"}}]},
              {"role":"user","content":"again"}]}
            """#))
        let request = try AnthropicMessagesCodec.decodeRequest(body)
        #expect(request.system == [.text("base"), .text("lead")])
        #expect(request.messages.map(\.role) == [.user, .system, .user])
        #expect(request.messages[1].parts == [.text("reminder", cache: .fields(["type": .string("ephemeral")]))])

        let chat = OpenAIChatCodec.encodeRequest(request, definition: nil).body
        #expect(chat["messages"]?.items?.compactMap { $0["role"]?.string } == ["system", "user", "system", "user"])
    }
}

private actor SavedLedgers {
    var all: [GatewayBudgetLedger] = []

    func add(_ ledger: GatewayBudgetLedger) {
        all.append(ledger)
    }
}
