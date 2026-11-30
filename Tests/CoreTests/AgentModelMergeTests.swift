import Testing
@testable import Core

@Suite("Gateway models offered beside an agent's own")
struct AgentModelMergeTests {
    @Test("a gateway model already in the agent's list is offered once")
    func mergesOnce() {
        let listed = [
            AgentModel(id: "opus", displayName: "Opus"),
            AgentModel(id: "gateway:LLM", displayName: "LLM (gateway)"),
        ]
        let offered = [
            AgentModel(id: "gateway:LLM", displayName: "LLM (gateway)"),
            AgentModel(id: "gateway:auto", displayName: "auto (gateway)"),
        ]
        #expect(AgentModelSource.merged(listed, offering: offered).map(\.id) == ["opus", "gateway:LLM", "gateway:auto"])
    }

    @Test("a source with the gateway added, merged with the gateway again, still lists each alias once")
    func addedSourceThenOfferedAgain() async throws {
        let offered = [AgentModel(id: "gateway:a", displayName: "a"), AgentModel(id: "gateway:b", displayName: "b")]
        let own = AgentModelSource(models: { [AgentModel(id: "sonnet", displayName: "Sonnet")] }, invalidate: {})
        let listed = try await own.adding { offered }.models()
        let merged = AgentModelSource.merged(listed, offering: offered)
        #expect(merged.map(\.id) == ["sonnet", "gateway:a", "gateway:b"])
    }
}
