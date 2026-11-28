import Testing
import Foundation
@testable import Core

@Suite
struct PiModelCatalogTests {
    private let listing = JSONValue.parse(#"""
    {"models":[
      {"id":"gpt-6-astra","name":"gpt-6-astra","api":"openai-completions","provider":"easycli","baseUrl":"http://127.0.0.1:14420/v1","reasoning":true,"input":["text","image"],"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0},"contextWindow":200000,"maxTokens":32000},
      {"id":"gpt-6-astra","name":"gpt-6-astra","reasoning":true,"input":["text"],"contextWindow":272000,"maxTokens":16384,"thinkingLevelMap":{"off":null,"minimal":null,"low":"low","medium":"medium","high":"high","xhigh":"xhigh","max":"max","ultra":"ultra"},"api":"cliproxyapi-codex-responses","provider":"cliproxyapi","baseUrl":"http://127.0.0.1:14420/backend-api/"},
      {"id":"probe-claude","name":"Probe Claude","api":"anthropic-messages","provider":"probe-anth","reasoning":false,"input":["text"]},
      {"id":"probe-claude","name":"Probe Claude","api":"anthropic-messages","provider":"probe-anth","reasoning":false,"input":["text"]},
      {"name":"no id"}
    ]}
    """#) ?? .null

    @Test("each model is named provider slash id, once")
    func names() {
        let models = PiModelCatalog.models(from: listing)
        #expect(models.map(\.id) == ["easycli/gpt-6-astra", "cliproxyapi/gpt-6-astra", "probe-anth/probe-claude"])
        #expect(models[0].displayName == "gpt-6-astra (easycli)")
    }

    @Test("a reasoning model without a level map offers Pi's base levels, defaulting to medium")
    func baseLevels() {
        let model = PiModelCatalog.models(from: listing)[0]
        #expect(model.supportedEfforts.map(\.id) == ["off", "minimal", "low", "medium", "high"])
        #expect(model.defaultEffort == "medium")
    }

    @Test("a level map offers only the documented levels it maps to something")
    func mappedLevels() {
        let model = PiModelCatalog.models(from: listing)[1]
        #expect(model.supportedEfforts.map(\.id) == ["low", "medium", "high", "xhigh", "max"])
        #expect(model.supportedEfforts.map(\.label) == ["Low", "Medium", "High", "Extra high", "Max"])
    }

    @Test("a model without reasoning offers no efforts")
    func noReasoning() {
        #expect(PiModelCatalog.models(from: listing)[2].supportedEfforts.isEmpty)
    }

    @Test("the model Pi starts on is the default")
    func currentIsDefault() {
        let current = JSONValue.object(["id": .string("probe-claude"), "provider": .string("probe-anth")])
        let models = PiModelCatalog.models(from: listing, current: current)
        #expect(models.filter(\.isDefault).map(\.id) == ["probe-anth/probe-claude"])
    }

    @Test("the live catalogue asks an offline, sessionless Pi and caches the answer")
    func live() async throws {
        let box = PiBox()
        box.reply(to: "get_available_models", with: listing)
        let catalog = PiModelCatalog.live(cwd: "/tmp", makeProcess: box.factory)
        let first = try await catalog.models()
        let second = try await catalog.models()
        #expect(first.count == 3)
        #expect(second == first)
        #expect(await catalog.fetchCount == 1)
        #expect(box.processes.count == 1)
        #expect(box.process.launch.arguments == ["--mode", "rpc", "--offline", "--no-session"])
        #expect(box.process.sentTypes.prefix(2) == ["get_available_models", "get_state"])
        #expect(first.filter(\.isDefault).isEmpty)
    }
}
