import Foundation
import Testing
@testable import Core

@Suite("Agent model lists that are remembered instead of asked for", .tags(.agentProtocol))
struct AgentModelMemoryTests {
    @Test("a list is remembered with its efforts, and the gateway's models are never written into it")
    func roundTrip() async throws {
        let store = try makeTestStore("agent-model-memory")
        let models = [
            AgentModel(
                id: "anthropic/claude", displayName: "Claude", isDefault: true,
                supportedEfforts: [AgentModelEffort(id: "high", label: "High")], defaultEffort: "high"
            ),
            AgentModel(id: "gateway:fast", displayName: "fast (gateway)"),
        ]
        await AgentModelMemory.save(models, for: .openCode, in: store)
        let back = await AgentModelMemory.load(.openCode, from: store)
        #expect(back == [models[0]])
        #expect(await AgentModelMemory.load(.custom, from: store).isEmpty)
        #expect(AgentModelMemory.decode("not json").isEmpty)
        #expect(AgentModelMemory.encode([]) == nil)
    }

    @Test("an agent that must not be started to list its models is read from memory by the composer")
    func onRequestKindsDoNotProbe() async throws {
        let store = try makeTestStore("agent-model-memory-sources")
        let sources = AgentModelSource.live(store: store)
        for kind in AgentModelMemory.listedOnRequest {
            let source = try #require(sources[kind])
            #expect(try await source.models().isEmpty, "\(kind) answered without being started")
        }
        await AgentModelMemory.save([AgentModel(id: "zen/big", displayName: "Big")], for: .openCode, in: store)
        #expect(try await sources[.openCode]?.models().map(\.id) == ["zen/big"])
    }

    @Test("the sentence says how many are remembered and why the list is not asked for")
    func wording() {
        #expect(AgentModelMemory.sentence(for: .openCode, remembered: 0).hasPrefix("No models are remembered for OpenCode yet."))
        #expect(AgentModelMemory.sentence(for: .openCode, remembered: 1).hasPrefix("1 model is remembered for OpenCode."))
        #expect(AgentModelMemory.sentence(for: .custom, remembered: 12).contains("because asking means starting it"))
    }

    @Test("Kilo's model listing is read line by line, and anything that is not provider/model is skipped")
    func kiloModels() {
        let output = "kilo/anthropic/claude-fable-5.1\nkilo/kilo-auto/balanced\n\nINFO something logged\nkilo/anthropic/claude-fable-5.1\n"
        #expect(KiloModelList.read(output).map(\.id) == ["kilo/anthropic/claude-fable-5.1", "kilo/kilo-auto/balanced"])
        #expect(KiloModelList.read("").isEmpty)
    }

    @Test("a custom agent counts as installed only when the caller says one resolves")
    func customInstalledRule() async {
        #expect(await AgentCatalog.installedKinds().contains(.custom) == false)
        #expect(await AgentCatalog.installedKinds(customInstalled: true).contains(.custom))
        #expect(await AgentCatalog.installedKinds().contains(.native))
    }
}
