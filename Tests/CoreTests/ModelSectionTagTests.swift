import Testing
@testable import Core

@Suite("Model section tags")
struct ModelSectionTagTests {
    private let models: [AgentKind: [AgentModel]] = [
        .antigravity: AntigravityModelList.parse(AntigravityWire.modelsStdout),
    ]

    @Test("a Claude model in the Antigravity section moves a Claude Code chat to Antigravity")
    func antigravitySectionWinsFromClaude() {
        let tag = ModelSectionTag.tag("claude-opus-4-6-thinking", in: .antigravity, running: .claudeCode, models: models)
        #expect(tag == "antigravity:claude-opus-4-6-thinking")
        let chosen = ModelSectionTag.choice(tag, running: .claudeCode, models: models)
        #expect(chosen.kind == .antigravity)
        #expect(chosen.model == "claude-opus-4-6-thinking")
    }

    @Test("a model in the Claude Code section moves an Antigravity chat to Claude Code")
    func claudeSectionWinsFromAntigravity() {
        let tag = ModelSectionTag.tag("claude-sonnet-4-6", in: .claudeCode, running: .antigravity, models: models)
        let chosen = ModelSectionTag.choice(tag, running: .antigravity, models: models)
        #expect(chosen.kind == .claudeCode)
        #expect(chosen.model == "claude-sonnet-4-6")
    }

    @Test("a model the running agent owns keeps its plain id, so the picker still shows it selected")
    func runningSectionStaysPlain() {
        #expect(ModelSectionTag.tag("claude-sonnet-4-6", in: .antigravity, running: .antigravity, models: models) == "claude-sonnet-4-6")
        #expect(ModelSectionTag.tag("gemini-3.8-flash-low", in: .antigravity, running: .claudeCode, models: models) == "gemini-3.8-flash-low")
        #expect(ModelSectionTag.tag("opus", in: .claudeCode, running: .claudeCode, models: models) == "opus")
    }

    @Test("a picker of thousands of models is tagged in well under a second, because the lookup is built once")
    func thousandsOfModelsTagQuickly() {
        let kinds: [AgentKind] = [.openCode, .kilo, .pi, .native, .codex]
        let models = Dictionary(uniqueKeysWithValues: kinds.map { kind in
            (kind, (0..<600).map { AgentModel(id: "\(kind.rawValue)/vendor-\($0)/model-\($0)", displayName: "Model \(kind.rawValue) \($0)") })
        })
        let lookup = ModelLookup(models)
        let began = ContinuousClock.now
        var moved = 0
        for kind in kinds {
            for model in models[kind] ?? [] where ModelSectionTag.tag(model.id, in: kind, running: .claudeCode, lookup: lookup) != model.id {
                moved += 1
            }
        }
        #expect(ContinuousClock.now - began < .seconds(1))
        #expect(moved == 0)
        #expect(ModelSectionTag.tag("kilo/vendor-3/model-3", in: .kilo, running: .pi, lookup: lookup) == "kilo/vendor-3/model-3")
        #expect(ModelSectionTag.tag("kilo/vendor-3/model-3", in: .pi, running: .kilo, lookup: lookup) == "pi:kilo/vendor-3/model-3")
    }

    @Test("the lookup answers as the list did: an exact id before a display name, and the first of two that read alike")
    func lookupKeepsTheListOrder() {
        let lookup = ModelLookup([
            .kilo: [
                AgentModel(id: "fast-one", displayName: "Big Model"),
                AgentModel(id: "big-model", displayName: "Other"),
                AgentModel(id: "Big_Model", displayName: "Third"),
                AgentModel(id: "named", displayName: "Shared Name"),
                AgentModel(id: "named-too", displayName: "shared-name"),
            ],
        ])
        #expect(lookup.model(named: "Big Model", on: .kilo) == "big-model")
        #expect(lookup.model(named: "shared name", on: .kilo) == "named")
        #expect(lookup.model(named: "   ", on: .kilo) == nil)
        #expect(lookup.model(named: "big-model", on: .pi) == nil)
        #expect(lookup.offers("Big_Model", on: .kilo))
        #expect(!lookup.offers("bigmodel", on: .kilo))
        #expect(ModelIdentifier.resolve("kilo:Shared Name", lookup: lookup).model == "named")
    }
}
