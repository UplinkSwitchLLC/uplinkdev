import Foundation
import Testing
@testable import Core

@Suite("Routing a harness through the gateway", .tags(.agentProtocol))
struct GatewayLaunchTests {
    private let launch = GatewayLaunch(
        environment: GatewayEnvironment(baseURL: "http://127.0.0.1:41414", token: "udgw-token"),
        model: "abliterated",
        offered: ["abliterated", "fast", "lab/local-27b"]
    )

    @Test("a gateway model is a name behind a prefix, and anything else is not one", arguments: [
        ("gateway:fast", "fast"), ("  gateway: lab/local-27b ", "lab/local-27b"),
    ])
    func names(model: String, name: String) {
        #expect(GatewayModelName.name(in: model) == name)
        #expect(GatewayModelName.isGateway(model))
    }

    @Test("an ordinary model id, or the bare prefix, routes nowhere", arguments: ["opus", "gateway:", "claude:opus", "", "gw:fast"])
    func notNames(model: String) {
        #expect(GatewayModelName.name(in: model) == nil)
    }

    @Test("the model id a harness is given is the alias alone, and the stored id is never rewritten to it")
    func identifier() {
        let resolved = ModelIdentifier.resolve(GatewayModelName.model(for: "fast"))
        #expect(resolved.model == "fast")
        #expect(resolved.routesThroughGateway)
        #expect(resolved.kind == nil)
        #expect(ModelIdentifier.correction(model: "gateway:fast", on: .claudeCode, hasSpoken: false) == nil)
        #expect(ModelIdentifier.resolve("opus").routesThroughGateway == false)
    }

    @Test("Claude Code is launched with the alias as its model and the gateway as its endpoint, after its own variables were cleared")
    func claudeCode() async throws {
        let store = try makeTestStore("gateway-launch-claude")
        let session = Session(workspaceID: WorkspaceID("w"), model: "gateway:abliterated")
        let argv = AgentRunner.argv(session: session, resume: nil)
        let index = try #require(argv.firstIndex(of: "--model"))
        #expect(argv[index + 1] == "abliterated")

        let runner = AgentRunner(
            workspacePath: "/tmp/w", session: session, store: store, segmentID: SessionSegmentID("s"), gateway: launch,
            inheritedEnvironment: ["ANTHROPIC_BASE_URL": "https://elsewhere.example", "ANTHROPIC_API_KEY": "sk-own", "PATH": "/usr/bin"]
        )
        let environment = await runner.launch().environment
        #expect(environment["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:41414")
        #expect(environment["ANTHROPIC_AUTH_TOKEN"] == "udgw-token")
        #expect(environment["ANTHROPIC_API_KEY"] == nil)
        #expect(environment["ANTHROPIC_DEFAULT_HAIKU_MODEL"] == "abliterated")
        #expect(environment["CLAUDE_CODE_SUBAGENT_MODEL"] == "abliterated")
    }

    @Test("without a gateway model nothing of the gateway reaches Claude Code")
    func claudeCodeUntouched() async throws {
        let store = try makeTestStore("gateway-launch-claude-plain")
        let session = Session(workspaceID: WorkspaceID("w"), model: "opus")
        let runner = AgentRunner(
            workspacePath: "/tmp/w", session: session, store: store, segmentID: SessionSegmentID("s"),
            inheritedEnvironment: ["PATH": "/usr/bin"]
        )
        let environment = await runner.launch().environment
        #expect(environment["ANTHROPIC_BASE_URL"] == nil)
        #expect(environment["ANTHROPIC_AUTH_TOKEN"] == nil)
    }

    @Test("Codex is given a provider of its own for this launch, over Responses, with the token in a variable it names")
    func codex() {
        let plain = CodexClient.launch(CodexClient.Configuration(executable: "codex", cwd: "/tmp/w", environment: ["PATH": "/usr/bin"]))
        #expect(plain.arguments.contains { $0.contains("model_provider") } == false)

        let routed = CodexClient.launch(CodexClient.Configuration(
            executable: "codex", cwd: "/tmp/w", environment: ["PATH": "/usr/bin", "OPENAI_API_KEY": "sk-own"], gateway: launch
        ))
        #expect(routed.arguments.contains(#"model_provider="uplinkdev""#))
        #expect(routed.arguments.contains(#"model_providers.uplinkdev.base_url="http://127.0.0.1:41414/v1""#))
        #expect(routed.arguments.contains(#"model_providers.uplinkdev.wire_api="responses""#))
        #expect(routed.arguments.contains(#"model_providers.uplinkdev.env_key="UPLINKDEV_GATEWAY_TOKEN""#))
        #expect(routed.environment["UPLINKDEV_GATEWAY_TOKEN"] == "udgw-token")
        #expect(routed.environment["OPENAI_API_KEY"] == nil)
        #expect(routed.arguments.contains { $0.contains("udgw-token") } == false, "the token must not be in argv, which ps shows")
    }

    @Test("Kilo and OpenCode are handed the gateway as an inline provider, each in its own variable, and name the model under it")
    func inlineProviders() throws {
        let kilo = ACPClient.launch(ACPClient.Configuration(
            dialect: .kilo, executable: "kilo", cwd: "/tmp/w", environment: ["PATH": "/usr/bin"],
            extraEnvironment: ACPDialect.kilo.environment(for: launch)
        ))
        #expect(kilo.arguments == ["acp"])
        let content = try #require(kilo.environment["KILO_CONFIG_CONTENT"])
        let inline = try #require(GatewayJSON.parse(content))
        let provider = try #require(inline["provider"]?["uplinkdev"])
        #expect(provider["options"]?["baseURL"]?.string == "http://127.0.0.1:41414/v1")
        #expect(provider["options"]?["apiKey"]?.string == "udgw-token")
        #expect(provider["models"]?.members?.map(\.key) == ["abliterated", "fast", "lab/local-27b"])
        #expect(ACPDialect.kilo.model(for: launch) == "uplinkdev/abliterated")

        #expect(ACPDialect.openCode.environment(for: launch).keys.sorted() == ["OPENCODE_CONFIG_CONTENT"])
        #expect(ACPDialect.kilo.environment(for: nil).isEmpty)
        #expect(ACPDialect.grok.environment(for: launch).isEmpty)
        #expect(ACPDialect.grok.model(for: launch) == "abliterated")
    }

    @Test("the model asked for is offered even when the gateway's list has moved on without it")
    func inlineKeepsTheChosenModel() throws {
        var moved = launch
        moved.offered = ["fast"]
        let inline = try #require(GatewayJSON.parse(moved.inlineConfiguration))
        #expect(inline["provider"]?["uplinkdev"]?["models"]?.members?.map(\.key) == ["abliterated", "fast"])
    }

    @Test("a session's launch names its own workspace's token, and a session with no gateway model gets none")
    func serviceLaunch() async throws {
        let provider = GatewayFixtures.provider("lab", wire: .openAIChat, base: "http://127.0.0.1:9/v1", models: [
            GatewayModelDefinition(model: "local-27b"),
        ])
        let alias = GatewayModelAlias(alias: "fast", primary: GatewayRouteTarget(provider: provider.id, model: "local-27b"))
        let service = await GatewayFixtures.service(GatewayConfiguration(providers: [provider], aliases: [alias]))
        defer { service.stop() }

        let routed = try #require(service.launch(for: Session(workspaceID: WorkspaceID("w1"), model: "gateway:fast")))
        #expect(routed.model == "fast")
        #expect(routed.offered == ["fast", "lab/local-27b"])
        #expect(service.tokens.caller(for: routed.environment.token) == .workspace(WorkspaceID("w1")))
        #expect(service.launch(for: Session(workspaceID: WorkspaceID("w1"), model: "opus")) == nil)

        let ask = Session(workspaceID: nil, model: "gateway:fast")
        let chat = try #require(service.launch(for: ask))
        #expect(service.tokens.caller(for: chat.environment.token) == .workspace(WorkspaceID("chat.\(ask.id.rawValue)")))

        #expect(service.agentModels().map(\.id) == ["gateway:fast", "gateway:lab/local-27b"])
        service.stop()
        #expect(service.agentModels().isEmpty)
        #expect(service.launch(for: Session(workspaceID: WorkspaceID("w1"), model: "gateway:fast")) == nil)
    }

    @Test("a harness's own models come first and the gateway's follow, and the gateway's alone are offered when the harness cannot list")
    func modelSources() async throws {
        let own = AgentModelSource(models: { [AgentModel(id: "opus", displayName: "Opus")] }, invalidate: {})
        let offered: @Sendable () -> [AgentModel] = { [AgentModel(id: "gateway:fast", displayName: "fast (gateway)")] }
        #expect(try await own.adding(offered).models().map(\.id) == ["opus", "gateway:fast"])

        struct Down: Error {}
        let failing = AgentModelSource(models: { throw Down() }, invalidate: {})
        #expect(try await failing.adding(offered).models().map(\.id) == ["gateway:fast"])
        await #expect(throws: Down.self) { _ = try await failing.adding { [] }.models() }

        let live = AgentModelSource.live()
        #expect(Set(AgentModelSource.gatewayKinds).isSubset(of: Set(live.keys)))
        #expect(try await live[.native]?.models().isEmpty == true)
    }
}
