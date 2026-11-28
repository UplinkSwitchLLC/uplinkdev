import Foundation
import Testing
@testable import Core

@Suite("Gateway wire inspector and settings wording", .tags(.agentProtocol))
struct GatewayWireInspectorTests {
    private func record(_ change: (inout GatewayRequestRecord) -> Void) -> GatewayRequestRecord {
        var record = GatewayRequestRecord(
            caller: .workspace(WorkspaceID("w1")), clientWire: .anthropicMessages, path: "/v1/messages",
            requestedModel: "abliterated", isStreaming: true
        )
        change(&record)
        return record
    }

    @Test("a finished request says where it went, how fast, how much was cached and what it cost")
    func finishedRow() {
        let row = WireInspectorRow(record { record in
            record.alias = "abliterated"
            record.provider = GatewayProviderID("lab")
            record.upstreamModel = "local-27b"
            record.upstreamHost = "10.0.0.5"
            record.upstreamWire = .openAIChat
            record.status = 200
            record.firstTokenAfter = 0.42
            record.duration = 2.42
            record.usage = GatewayUsage(freshInput: 1_000, cacheRead: 3_000, output: 200)
            record.cost = 0.0123
        })
        #expect(row.standing == .succeeded)
        #expect(row.title == "abliterated")
        #expect(row.route == "lab/local-27b \u{00B7} 10.0.0.5")
        #expect(row.status == "200")
        #expect(row.timing == "first token 420 ms \u{00B7} total 2.4 s \u{00B7} 100 tok/s")
        #expect(row.tokens == "4.0k in \u{00B7} 200 out")
        #expect(row.cache == "75%")
        #expect(row.cost == "$0.01")
        #expect(row.detail == ["Translated from Anthropic Messages to OpenAI Chat Completions."])
    }

    @Test("a request still running has no status yet, and one with no price says so and never shows zero dollars")
    func runningAndUnpriced() {
        let running = WireInspectorRow(record { _ in })
        #expect(running.standing == .running)
        #expect(running.status == "\u{2026}")
        #expect(running.cost.isEmpty)
        let unpriced = WireInspectorRow(record { record in
            record.status = 200
            record.duration = 1
            record.usage = GatewayUsage(freshInput: 10, output: 5)
        })
        #expect(unpriced.cost == "unpriced")
    }

    @Test("a failure leads the detail, then each provider that was tried first, then what was left out")
    func failureDetail() {
        let row = WireInspectorRow(record { record in
            record.status = 503
            record.duration = 0.2
            record.failure = "down"
            record.hops = [GatewayHop(provider: GatewayProviderID("first"), model: "big", host: "a.example", status: 429, reason: "slow down")]
            record.notes = ["left out: logit_bias"]
        })
        #expect(row.standing == .failed)
        #expect(row.detail == ["down", "Tried first/big at a.example first: 429, slow down", "left out: logit_bias"])
    }

    @Test("rows are newest first")
    func newestFirst() {
        let older = record { $0.alias = "one" }
        let newer = record { $0.alias = "two" }
        #expect(WireInspectorRow.rows([older, newer]).map(\.title) == ["two", "one"])
    }

    @Test("the summary counts, and leaves out what it has no figure for")
    func summary() {
        #expect(WireInspectorRow.summary(GatewayTraffic([])) == "No requests yet.")
        let one = record { record in
            record.status = 200
            record.duration = 1
            record.firstTokenAfter = 0.5
            record.usage = GatewayUsage(freshInput: 50, cacheRead: 50, output: 10)
            record.cost = 1.5
        }
        let failed = record { record in
            record.status = 500
            record.duration = 1
        }
        #expect(WireInspectorRow.summary(GatewayTraffic([one, failed]))
            == "2 requests \u{00B7} 1 failed \u{00B7} cache 50% \u{00B7} first token 500 ms \u{00B7} $1.50")
    }

    @Test("counts and durations read at a glance", arguments: [
        (999, "999"), (1_000, "1.0k"), (25_400, "25.4k"), (1_250_000, "1.25M"),
    ])
    func counts(tokens: Int, text: String) {
        #expect(WireInspectorRow.count(tokens) == text)
    }

    @Test("a JSON body is indented with its keys in the order they were sent, and anything else is shown as it is")
    func prettyBodies() {
        let body = Data(#"{"model":"m","tools":[{"name":"b","input_schema":{"type":"object","required":[]}}],"stream":true}"#.utf8)
        #expect(WireInspectorRow.pretty(body) == """
            {
              "model": "m",
              "tools": [
                {
                  "name": "b",
                  "input_schema": {
                    "type": "object",
                    "required": []
                  }
                }
              ],
              "stream": true
            }
            """)
        #expect(WireInspectorRow.pretty(Data("event: ping\ndata: {}\n\n".utf8)) == "event: ping\ndata: {}\n\n")
        #expect(WireInspectorRow.pretty(nil).isEmpty)
        let long = WireInspectorRow.pretty(Data(repeating: 0x61, count: 300), limit: 100)
        #expect(long.hasPrefix(String(repeating: "a", count: 100) + "\n["))
        #expect(long.contains("200 more bytes"))
    }

    @Test("a provider's line says its protocol, host, models and whether a key is held")
    func providerSummary() {
        var provider = GatewayProvider(
            id: GatewayProviderID("lab"), displayName: "Lab", wire: .openAIChat, baseURL: "http://10.0.0.5:8080/v1",
            discovered: ["a", "b"]
        )
        #expect(GatewaySettingsWording.providerSummary(provider, hasKey: true)
            == "OpenAI Chat Completions \u{00B7} 10.0.0.5 \u{00B7} 2 models \u{00B7} key in Keychain")
        provider.discovered = []
        provider.authStyle = .none
        #expect(GatewaySettingsWording.providerSummary(provider, hasKey: false)
            == "OpenAI Chat Completions \u{00B7} 10.0.0.5 \u{00B7} no models yet \u{00B7} no key needed")
    }

    @Test("an alias's line reads as its route: primary, fallbacks in order, and what guards them")
    func aliasSummary() {
        let lab = GatewayProviderID("lab")
        let cloud = GatewayProviderID("cloud")
        var alias = GatewayModelAlias(alias: "fast", primary: GatewayRouteTarget(provider: lab, model: "m", reasoningEffort: "high"))
        #expect(GatewaySettingsWording.aliasSummary(alias) == "lab/m (high)")
        alias.fallbacks = [GatewayRouteTarget(provider: cloud, model: "big")]
        alias.maxRequestCost = 0.5
        #expect(GatewaySettingsWording.aliasSummary(alias)
            == "lab/m (high) \u{00B7} then cloud/big \u{00B7} sticky \u{00B7} fallbacks under $0.50 a request")
        alias.failsOver = false
        alias.pinsConversations = false
        alias.maxRequestCost = nil
        #expect(GatewaySettingsWording.aliasSummary(alias) == "lab/m (high) \u{00B7} fallbacks off: cloud/big")
    }

    @Test("typed numbers are read forgivingly and refused when they are not numbers", arguments: [
        ("3", 3.0), (" 0.30 ", 0.3), ("0", 0.0),
    ])
    func numbers(text: String, value: Double) {
        #expect(GatewaySettingsWording.number(text) == value)
    }

    @Test("blank, negative and wordy input is no number")
    func notNumbers() {
        #expect(GatewaySettingsWording.number("") == nil)
        #expect(GatewaySettingsWording.number("-1") == nil)
        #expect(GatewaySettingsWording.number("lots") == nil)
        #expect(GatewaySettingsWording.whole("200,000") == 200_000)
        #expect(GatewaySettingsWording.whole("0") == nil)
        #expect(GatewaySettingsWording.plain(3) == "3")
        #expect(GatewaySettingsWording.plain(0.3) == "0.3")
        #expect(GatewaySettingsWording.discovery(found: 0) == "Reached. It lists no models.")
        #expect(GatewaySettingsWording.discovery(found: 12) == "Reached. 12 models.")
    }
}
