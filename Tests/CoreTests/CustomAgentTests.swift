import Testing
import Foundation
@testable import Core

private let gateway = GatewayLaunch(
    environment: GatewayEnvironment(baseURL: "http://127.0.0.1:41414", token: "udgw-token"),
    model: "fast",
    offered: ["fast"]
)

private func agent(
    id: String = "a1",
    name: String = "Gemini",
    executable: String = "/bin/cat",
    mechanism: CustomAgent.ModelMechanism = .configOption,
    environment: [String: String] = [:]
) -> CustomAgent {
    CustomAgent(
        id: CustomAgentID(id),
        name: name,
        executable: executable,
        arguments: ["--experimental-acp"],
        environment: environment,
        modelMechanism: mechanism,
        approveEverythingArguments: ["--yolo"]
    )
}

@Suite("Custom agent models")
struct CustomAgentModelTests {
    @Test("a custom model names its agent before two colons, and an empty model is the agent's default")
    func parse() throws {
        let named = try #require(CustomAgentModel.parse("a1::gemini-3-pro"))
        #expect(named.agent == CustomAgentID("a1"))
        #expect(named.model == "gemini-3-pro")
        let bare = try #require(CustomAgentModel.parse("a1::"))
        #expect(bare.usesDefaultModel)
        #expect(CustomAgentModel.parse("a1::lab/x::y")?.model == "lab/x::y")
        #expect(CustomAgentModel.parse("gemini-3-pro") == nil)
        #expect(CustomAgentModel.parse("::x") == nil)
        #expect(CustomAgentModel.parse("a1::gateway:fast")?.gatewayName == "fast")
    }

    @Test("formatting and parsing give the same model back")
    func roundTrip() {
        #expect(CustomAgentModel.format(CustomAgentID("a1"), model: "m") == "a1::m")
        #expect(CustomAgentModel.format(CustomAgentID("a1")) == "a1::")
        #expect(CustomAgentModel.parse(CustomAgentModel(agent: CustomAgentID("a1"), model: "m").formatted)?.model == "m")
        #expect(CustomAgentModel.wireModel("a1::m") == "m")
        #expect(CustomAgentModel.wireModel("plain") == "plain")
    }

    @Test("a custom session on a gateway model is routed as that gateway model")
    func gatewaySession() throws {
        let session = Session(workspaceID: WorkspaceID("w"), model: "a1::gateway:fast", agentKind: .custom)
        #expect(CustomAgentModel.gatewaySession(session)?.model == "gateway:fast")
        #expect(CustomAgentModel.gatewaySession(Session(workspaceID: WorkspaceID("w"), model: "a1::m", agentKind: .custom)) == nil)
        #expect(CustomAgentModel.gatewaySession(Session(workspaceID: WorkspaceID("w"), model: "a1::gateway:fast", agentKind: .kilo)) == nil)
    }
}

@Suite("Custom agent registry", .scratchDirectory)
struct CustomAgentListTests {
    @Test("an agent with no name, no executable or a bad variable is refused in sentences")
    func validation() {
        var broken = agent(name: " ", executable: "", mechanism: .flag(" "), environment: ["1BAD": "x", "OK": "keychain:"])
        broken.gatewayBaseURLVariable = "OPENAI_BASE_URL"
        let problems = CustomAgentWording.problems(with: broken)
        #expect(problems.contains("Give the agent a name."))
        #expect(problems.contains("Name the executable, as a path or a command on the PATH."))
        #expect(problems.contains("Name the flag that chooses the model, for example --model."))
        #expect(problems.contains("1BAD is not an environment variable name."))
        #expect(problems.contains("OK names the keychain but no reference after keychain:."))
        #expect(problems.contains("The gateway needs both a base URL variable and a key variable, or neither."))
        #expect(problems.allSatisfy { $0.hasSuffix(".") })
        #expect(CustomAgentWording.problems(with: agent()).isEmpty)
    }

    @Test("two agents may not share a name")
    func duplicateNames() {
        let list = CustomAgentList(agents: [agent(id: "a1", name: "Gemini")])
        #expect(list.problems(with: agent(id: "a2", name: "gemini")) == [CustomAgentWording.duplicateName("gemini")])
        #expect(list.problems(with: agent(id: "a1", name: "Gemini")).isEmpty)
    }

    @Test("the registry is kept as JSON under agents.custom and read back whole")
    func persistence() async throws {
        let store = try makeTestStore("custom-agents")
        var list = CustomAgentList()
        list.save(agent(id: "a1"))
        list.save(agent(id: "a2", name: "Kiro", mechanism: .none))
        list.save(agent(id: "a1", name: "Gemini 2"))
        try await list.save(to: store)
        let raw = try #require(try await store.setting(CustomAgentList.key))
        #expect(CustomAgentList.key == "agents.custom")
        #expect(raw.contains("Kiro"))
        let loaded = await CustomAgentList.load(from: store)
        #expect(loaded == list)
        #expect(loaded.agents.map(\.name) == ["Gemini 2", "Kiro"])
        #expect(loaded.agent(forModel: "a2::")?.modelMechanism == CustomAgent.ModelMechanism.none)
        list.delete(id: CustomAgentID("a1"))
        list.delete(id: CustomAgentID("a2"))
        try await list.save(to: store)
        #expect(try await store.setting(CustomAgentList.key) == nil)
        #expect(CustomAgentList.decode("not json") == CustomAgentList())
    }

    @Test("a keychain value is read through the secrets at launch, and one the keychain lacks is left out")
    func keychainValues() throws {
        let secrets = GatewaySecrets.inMemory(["provider.openrouter": "sk-or"])
        let held = agent(environment: ["OPENROUTER_API_KEY": "keychain:provider.openrouter", "MISSING": "keychain:nothing", "PLAIN": "1"])
        let launched = held.launchEnvironment(secrets: secrets)
        #expect(launched == ["OPENROUTER_API_KEY": "sk-or", "PLAIN": "1"])
        let stored = try held.storingSecret("sk-new", as: "NEW_KEY", in: secrets)
        #expect(stored.environment["NEW_KEY"] == "keychain:agent.a1.NEW_KEY")
        #expect(secrets.read("agent.a1.NEW_KEY") == "sk-new")
        #expect(!(stored.environment.values.contains("sk-new")))
        try stored.forgettingSecrets(in: secrets)
        #expect(secrets.read("agent.a1.NEW_KEY") == nil)
        #expect(secrets.read("provider.openrouter") == "sk-or")
    }

    @Test("the templates fill in Gemini and Kiro")
    func templates() {
        #expect(CustomAgent.templates.map(\.id) == ["gemini", "kiro"])
        let gemini = CustomAgent.templates[0].agent(id: CustomAgentID("g"))
        #expect(gemini.executable == "gemini")
        #expect(gemini.arguments == ["--experimental-acp"])
        #expect(CustomAgentWording.problems(with: gemini).isEmpty)
        #expect(CustomAgentWording.arguments(from: "  acp   --stdio ") == ["acp", "--stdio"])
    }
}

@Suite("Custom agent dialect", .scratchDirectory)
struct CustomAgentDialectTests {
    @Test("a custom agent launches with its own executable, arguments and approve flag")
    func launch() {
        let dialect = ACPDialect.custom(agent())
        #expect(dialect.kind == .custom)
        #expect(dialect.name == "Gemini")
        #expect(dialect.executable(override: "/ignored") == "/bin/cat")
        #expect(dialect.arguments(model: "m", effort: "high", alwaysApprove: true) == ["--experimental-acp", "--yolo"])
        #expect(dialect.modelSelection == .configOption)
        #expect(!dialect.answersAsksWhenBypassing)
        let flagged = ACPDialect.custom(agent(mechanism: .flag("--model")))
        #expect(flagged.modelSelection == .launchFlag)
        #expect(flagged.arguments(model: "gemini-3", effort: "", alwaysApprove: false) == ["--experimental-acp", "--model", "gemini-3"])
        #expect(ACPDialect.custom(agent(mechanism: .none)).modelSelection == .none)
        #expect(dialect.wireModel(fromSessionModel: "a1::gemini-3") == "gemini-3")
    }

    @Test("the launch environment carries the agent's values after the account environment, and the gateway where it asks for it")
    func environment() throws {
        var routed = agent(environment: ["OPENAI_API_KEY": "keychain:k", "MODE": "fast"])
        routed.gatewayBaseURLVariable = "OPENAI_BASE_URL"
        routed.gatewayTokenVariable = "OPENAI_API_KEY"
        let dialect = ACPDialect.custom(routed)
        let secrets = GatewaySecrets.inMemory(["k": "sk-own"])
        let plain = dialect.environment(for: nil, permissionMode: .auto, secrets: secrets)
        #expect(plain == ["OPENAI_API_KEY": "sk-own", "MODE": "fast"])
        let viaGateway = dialect.environment(for: gateway, permissionMode: .auto, secrets: secrets)
        #expect(viaGateway["OPENAI_BASE_URL"] == "http://127.0.0.1:41414/v1")
        #expect(viaGateway["OPENAI_API_KEY"] == "udgw-token")
        let launch = ACPClient.launch(ACPClient.Configuration(
            dialect: dialect, executable: dialect.executable(override: nil), cwd: "/tmp/w",
            environment: ["OPENAI_API_KEY": "sk-inherited", "PATH": "/usr/bin"], extraEnvironment: plain
        ))
        #expect(launch.environment["OPENAI_API_KEY"] == "sk-own")
        #expect(launch.environment["MODE"] == "fast")
        #expect(launch.arguments == ["--experimental-acp"])

        var inline = agent()
        inline.gatewayVariable = "OPENCODE_CONFIG_CONTENT"
        let content = ACPDialect.custom(inline).environment(for: gateway, permissionMode: .plan, secrets: secrets)["OPENCODE_CONFIG_CONTENT"]
        let parsed = try #require(content.flatMap(GatewayJSON.parse))
        #expect(parsed["provider"]?["uplinkdev"] != nil)
        #expect(parsed["permission"] == nil)
        #expect(ACPDialect.custom(inline).model(for: gateway) == "uplinkdev/fast")
    }

    @Test("a custom chat finds its agent in the registry when it starts, and sets the model named after it")
    func runnerResolvesTheAgent() async throws {
        let store = try makeTestStore("custom-runner")
        try await CustomAgentList(agents: [agent()]).save(to: store)
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r-\(UUID().uuidString)"))
        let workspace = try await store.upsert(Workspace(repoID: repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main"))
        let session = try await store.upsert(Session(
            workspaceID: workspace.id, model: "a1::gemini-3", agentKind: .custom, permissionMode: .acceptEdits
        ))
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object([:]))
        box.reply(to: "session/new", with: .object(["sessionId": .string("s1")]))
        box.ignore("session/prompt")
        let runner = ACPRunner(
            dialect: .unregistered, workspacePath: "/tmp/w", session: session, store: store,
            segmentID: try await activeSegmentID(store, session),
            makeClient: { ACPClient(configuration: $0, makeProcess: box.factory) }
        )
        defer { runner.terminateNow() }
        try await runner.send("hello")
        await waitUntil("the prompt sent", within: .seconds(2)) { box.process.sentMethods.contains("session/prompt") }
        #expect(box.process.launch.executable == "/bin/cat")
        #expect(box.process.launch.arguments == ["--experimental-acp"])
        let model = box.process.sentFrame { $0["method"]?.stringValue == "session/set_config_option" }
        #expect(model?["params"]?["value"] == .string("gemini-3"))
    }

    @Test("an agent that advertises session capabilities without close is not sent session/close, and one that loads is resumed by load")
    func closeAndLoadFollowTheAdvertisement() async throws {
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object(["agentCapabilities": .object([
            "loadSession": .bool(true), "sessionCapabilities": .object([:]),
        ])]))
        box.reply(to: "session/load", with: .object([:]))
        let dialect = ACPDialect.custom(agent())
        let client = ACPClient(
            configuration: ACPClient.Configuration(dialect: dialect, executable: "/bin/cat", cwd: "/tmp/w", environment: [:]),
            makeProcess: box.factory
        )
        try await client.start()
        let resumed = try await client.resumeSession("old", cwd: "/tmp/w")
        #expect(resumed.id == "old")
        await client.closeSession("old")
        #expect(box.process.sentMethods == ["initialize", "initialized", "session/load"])
        await client.stop()
    }

    @Test("a custom chat whose agent was removed says so rather than starting anything")
    func runnerWithoutTheAgent() async throws {
        let store = try makeTestStore("custom-runner-missing")
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r-\(UUID().uuidString)"))
        let workspace = try await store.upsert(Workspace(repoID: repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main"))
        let stored = try await store.upsert(Session(workspaceID: workspace.id, model: "gone::m", agentKind: .custom))
        let runner = ACPRunner(
            dialect: .unregistered, workspacePath: "/tmp/w", session: stored, store: store,
            segmentID: try await activeSegmentID(store, stored),
            makeClient: { configuration in
                Issue.record("no client should start")
                return ACPClient(configuration: configuration)
            }
        )
        await #expect(throws: CustomAgentError.notRegistered(model: "gone::m")) { try await runner.send("hello") }
    }
}

@Suite("Custom agent discovery", .scratchDirectory)
struct CustomAgentDiscoveryTests {
    @Test("every registered agent's models are listed under its id, and one that lists none is offered as itself")
    func listing() async {
        var routed = agent(id: "a2", name: "Kiro", mechanism: .none)
        routed.gatewayVariable = "OPENCODE_CONFIG_CONTENT"
        let both = [agent(), routed]
        let catalog = CustomAgentModelCatalog(
            agents: { both },
            discover: { agent in
                agent.id == CustomAgentID("a1") ? [ACPModel(id: "gemini-3", displayName: "Gemini 3", isDefault: true)] : []
            },
            gatewayModels: { [AgentModel(id: "gateway:fast", displayName: "fast (gateway)")] }
        )
        let models = await catalog.models()
        #expect(models.map(\.id) == ["a1::gemini-3", "a2::", "a2::gateway:fast"])
        #expect(models.map(\.displayName) == ["Gemini: Gemini 3", "Kiro", "Kiro: fast (gateway)"])
        _ = await catalog.models()
        #expect(await catalog.discoveryCount == 2)
    }

    @Test("an agent that fails discovery is still offered as itself")
    func failure() async {
        let catalog = CustomAgentModelCatalog(agents: { [agent()] }, discover: { _ in throw ACPClientError.notInitialized })
        #expect(await catalog.models().map(\.id) == ["a1::"])
    }

    @Test("the Test button's handshake reports the agent's own name and version, or why it did not answer")
    func handshake() async {
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object(["agentInfo": .object(["name": .string("Gemini CLI"), "version": .string("0.9")])]))
        let answered = await CustomAgentProbe.handshake(agent(), cwd: "/tmp/w", secrets: .inMemory()) {
            ACPClient(configuration: $0, makeProcess: box.factory)
        }
        #expect(answered == CustomAgentProbe.Answer(succeeded: true, sentence: "Gemini CLI 0.9 answered."))
        #expect(box.process.sentMethods == ["initialize", "initialized"])

        let refusing = ProcessBox()
        refusing.fail("initialize", code: -32603, message: "boom")
        let failed = await CustomAgentProbe.handshake(agent(), cwd: "/tmp/w", secrets: .inMemory()) {
            ACPClient(configuration: $0, makeProcess: refusing.factory)
        }
        #expect(!failed.succeeded)
        #expect(failed.sentence.hasPrefix("The agent did not answer:"))

        let missing = await CustomAgentProbe.handshake(agent(executable: "/nowhere/agent"), cwd: "/tmp/w", secrets: .inMemory())
        #expect(missing.sentence == "The agent did not answer: /nowhere/agent was not found.")
    }
}
