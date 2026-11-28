import Foundation
import Testing
@testable import Core

@Suite("MCP hub: what each harness is handed", .scratchDirectory)
struct MCPHubInjectionTests {
    static let attachment = BridgeAttachment(shimPath: "/opt/bridge", socketPath: "/tmp/s", token: "tok", role: .workspace)

    static let secrets = GatewaySecrets.inMemory([
        "mcp.f.env.API_KEY": "sk-1",
        "mcp.d.header.Authorization": "Bearer d",
        "mcp.l.header.X-Key": "k2",
    ])

    static let definitions = [
        MCPServerDefinition(id: MCPServerID("f"), name: "files", transport: .stdio(
            command: "npx", arguments: ["-y", "fs"], environment: ["LOG": "debug", "API_KEY": "keychain:mcp.f.env.API_KEY"]
        )),
        MCPServerDefinition(id: MCPServerID("d"), name: "docs", transport: .http(
            url: "https://docs.example/mcp", headers: ["X-Team": "tools", "Authorization": "keychain:mcp.d.header.Authorization"]
        )),
        MCPServerDefinition(id: MCPServerID("l"), name: "legacy", transport: .sse(
            url: "https://old.example/sse", headers: ["X-Key": "keychain:mcp.l.header.X-Key"]
        )),
    ]

    static var servers: [MCPServerLaunch] { definitions.map { MCPServerLaunch.resolve($0, secrets: secrets) } }

    static var bridgeEntry: String {
        get throws {
            let whole = String(decoding: try BridgeRegistration.claudeConfig(attachment), as: UTF8.self)
            return String(whole.dropFirst(#"{"mcpServers":{"#.count).dropLast(2))
        }
    }

    @Test("Claude Code gets one config file with the bridge exactly as before and secrets only as variables")
    func claude() throws {
        let built = try MCPInjection.claude(bridge: Self.attachment, servers: Self.servers)
        let text = String(decoding: built.config, as: UTF8.self)
        #expect(text == #"{"mcpServers":{"docs":{"headers":{"Authorization":"${UPLINKDEV_MCP_SECRET_2}","X-Team":"tools"},"type":"http","url":"https:\/\/docs.example\/mcp"},"files":{"args":["-y","fs"],"command":"npx","env":{"API_KEY":"${UPLINKDEV_MCP_SECRET_1}","LOG":"debug"}},"legacy":{"headers":{"X-Key":"${UPLINKDEV_MCP_SECRET_3}"},"type":"sse","url":"https:\/\/old.example\/sse"},"uplinkdev-workspace-bridge":{"args":[],"command":"\/opt\/bridge","env":{"UD_BRIDGE_ROLE":"workspace","UD_BRIDGE_SOCKET":"\/tmp\/s","UD_BRIDGE_TOKEN":"tok"}}}}"#)
        #expect(text.contains(try Self.bridgeEntry))
        #expect(built.environment == [
            "UPLINKDEV_MCP_SECRET_1": "sk-1", "UPLINKDEV_MCP_SECRET_2": "Bearer d", "UPLINKDEV_MCP_SECRET_3": "k2",
        ])
        for secret in ["sk-1", "Bearer d", "k2"] { #expect(!text.contains(secret)) }
        #expect(try MCPInjection.claude(bridge: Self.attachment, servers: []).config == BridgeRegistration.claudeConfig(Self.attachment))
    }

    @Test("the Claude file is written mode 0600 where the bridge's own file is, and the runner passes it and the variables")
    func claudeRunner() async throws {
        let directory = TestScratch.unique("mcp-claude")
        let bridgePath = try BridgeRegistration.writeClaudeConfig(Self.attachment, sessionID: SessionID("s-1"), directory: directory)
        let store = try makeTestStore("mcp-claude")
        let session = try await store.upsert(Session(workspaceID: nil, model: "opus", effort: "", agentKind: .claudeCode))
        let runner = AgentRunner(
            workspacePath: "/tmp/w", session: session, store: store, segmentID: try await activeSegmentID(store, session),
            mcpConfigPath: bridgePath, bridge: Self.attachment, mcpServers: Self.servers, inheritedEnvironment: [:]
        )
        let launch = await runner.launch()
        let index = try #require(launch.arguments.firstIndex(of: "--mcp-config"))
        let path = launch.arguments[index + 1]
        #expect((path as NSString).deletingLastPathComponent == directory)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == MCPInjection.claude(bridge: Self.attachment, servers: Self.servers).config)
        #expect(launch.environment["UPLINKDEV_MCP_SECRET_1"] == "sk-1")
        #expect(launch.arguments.filter { $0 == "--mcp-config" }.count == 1)

        let plain = AgentRunner(
            workspacePath: "/tmp/w", session: session, store: store, segmentID: try await activeSegmentID(store, session),
            mcpConfigPath: bridgePath, bridge: Self.attachment, inheritedEnvironment: [:]
        )
        #expect(await plain.launch().arguments.contains(bridgePath))
    }

    @Test("Codex gets -c overrides for stdio and HTTP, secrets through its environment, and SSE is left out")
    func codex() {
        let built = MCPInjection.codex(servers: Self.servers)
        #expect(built.arguments == [
            "-c", #"mcp_servers.files.command="npx""#,
            "-c", #"mcp_servers.files.args=["-y","fs"]"#,
            "-c", #"mcp_servers.files.env={"LOG"="debug"}"#,
            "-c", #"mcp_servers.files.env_vars=["API_KEY"]"#,
            "-c", #"mcp_servers.docs.url="https://docs.example/mcp""#,
            "-c", #"mcp_servers.docs.http_headers={"X-Team"="tools"}"#,
            "-c", #"mcp_servers.docs.env_http_headers={"Authorization"="UPLINKDEV_MCP_SECRET_1"}"#,
        ])
        #expect(built.environment == ["API_KEY": "sk-1", "UPLINKDEV_MCP_SECRET_1": "Bearer d"])
        #expect(built.skipped == [MCPSkip(server: "legacy", harness: .codex, reason: "connects to stdio and streamable HTTP servers only.")])
        for secret in ["sk-1", "Bearer d"] { #expect(!built.arguments.joined().contains(secret)) }

        let launch = CodexClient.launch(CodexClient.Configuration(
            executable: "codex", cwd: "/w", environment: [:], bridge: Self.attachment, mcpServers: Self.servers
        ))
        let bridge = BridgeRegistration.codexArguments(Self.attachment)
        #expect(Array(launch.arguments.prefix(CodexClient.arguments.count + bridge.count)) == CodexClient.arguments + bridge)
        #expect(launch.arguments.contains(#"mcp_servers.files.env_vars=["API_KEY"]"#))
        #expect(launch.environment["UPLINKDEV_MCP_SECRET_1"] == "Bearer d")
    }

    @Test("Codex leaves out a stdio server whose secret it cannot be handed or that clashes with another")
    func codexRefusals() {
        let stripped = MCPServerLaunch(name: "a", transport: .stdio(command: "a", arguments: [], environment: [
            MCPLaunchValue(name: "OPENAI_API_KEY", value: "o", isSecret: true),
        ]))
        let first = MCPServerLaunch(name: "b", transport: .stdio(command: "b", arguments: [], environment: [
            MCPLaunchValue(name: "TOKEN", value: "1", isSecret: true),
        ]))
        let clash = MCPServerLaunch(name: "c", transport: .stdio(command: "c", arguments: [], environment: [
            MCPLaunchValue(name: "TOKEN", value: "2", isSecret: true),
        ]))
        let built = MCPInjection.codex(servers: [stripped, first, clash])
        #expect(built.skipped.map(\.server) == ["a", "c"])
        #expect(built.environment == ["TOKEN": "1"])
        #expect(built.arguments.allSatisfy { !$0.hasPrefix("mcp_servers.a.") && !$0.hasPrefix("mcp_servers.c.") })
    }

    @Test("an ACP agent gets the bridge first, stdio always, and HTTP or SSE only when it advertised them")
    func acp() throws {
        let capabilities = ACPAgentCapabilities.decode(try #require(JSONValue.parse(
            #"{"agentCapabilities":{"mcpCapabilities":{"http":true,"sse":false}}}"#
        )))
        #expect(capabilities.takesHTTPServers && !capabilities.takesSSEServers)
        let built = MCPInjection.acp(bridge: Self.attachment, servers: Self.servers, capabilities: capabilities)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(built.servers), as: UTF8.self)
        #expect(text == #"[{"args":[],"command":"/opt/bridge","env":[{"name":"UD_BRIDGE_ROLE","value":"workspace"},{"name":"UD_BRIDGE_SOCKET","value":"/tmp/s"},{"name":"UD_BRIDGE_TOKEN","value":"tok"}],"name":"uplinkdev-workspace-bridge"},{"args":["-y","fs"],"command":"npx","env":[{"name":"API_KEY","value":"sk-1"},{"name":"LOG","value":"debug"}],"name":"files"},{"headers":[{"name":"Authorization","value":"Bearer d"},{"name":"X-Team","value":"tools"}],"name":"docs","type":"http","url":"https://docs.example/mcp"}]"#)
        #expect(built.servers.first == BridgeRegistration.acpServers(Self.attachment).first)
        #expect(built.skipped == [MCPSkip(server: "legacy", harness: .acp, reason: "did not say it takes SSE servers.")])

        let silent = MCPInjection.acp(bridge: nil, servers: Self.servers, capabilities: ACPAgentCapabilities())
        #expect(silent.servers.count == 1)
        #expect(silent.skipped.map(\.server) == ["docs", "legacy"])
    }

    @Test("Pi gets one generated extension: the gateway when routed, the bridge it never had, and the hub, secrets by variable")
    func pi() throws {
        let gateway = GatewayLaunch(
            environment: GatewayEnvironment(baseURL: "http://127.0.0.1:47123", token: "gw-token"), model: "fast"
        )
        let built = try #require(PiSessionExtension.build(gateway: gateway, bridge: Self.attachment, servers: Self.servers))
        #expect(built.text == """
        export default function (pi) {
          \(PiGatewayExtension.registration(for: gateway))
          pi.registerMcpServer("uplinkdev-workspace-bridge", {"command":"/opt/bridge","args":[],"env":{"UD_BRIDGE_ROLE":"${UD_BRIDGE_ROLE}","UD_BRIDGE_SOCKET":"${UD_BRIDGE_SOCKET}","UD_BRIDGE_TOKEN":"${UD_BRIDGE_TOKEN}"},"exposure":"direct"});
          pi.registerMcpServer("files", {"command":"npx","args":["-y","fs"],"env":{"API_KEY":"${UPLINKDEV_MCP_SECRET_1}","LOG":"debug"}});
          pi.registerMcpServer("docs", {"url":"https://docs.example/mcp","headers":{"Authorization":"${UPLINKDEV_MCP_SECRET_2}","X-Team":"tools"}});
        }

        """)
        #expect(built.environment == [
            "UPLINKDEV_GATEWAY_TOKEN": "gw-token",
            "UD_BRIDGE_ROLE": "workspace", "UD_BRIDGE_SOCKET": "/tmp/s", "UD_BRIDGE_TOKEN": "tok",
            "UPLINKDEV_MCP_SECRET_1": "sk-1", "UPLINKDEV_MCP_SECRET_2": "Bearer d",
        ])
        #expect(built.skipped == [MCPSkip(server: "legacy", harness: .pi, reason: "does not take the legacy SSE transport.")])
        for secret in ["sk-1", "Bearer d", "tok", "gw-token"] { #expect(!built.text.contains(secret)) }

        #expect(PiSessionExtension.build(gateway: nil, bridge: nil, servers: []) == nil)
        #expect(PiSessionExtension.build(gateway: gateway, bridge: nil, servers: [])?.text == PiGatewayExtension.text(for: gateway))

        let path = try built.write(sessionID: SessionID("s-9"), in: TestScratch.unique("pi-mcp"))
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test("a Pi chat loads the generated extension with the bridge and the hub, secrets only in its environment")
    func piRunner() async throws {
        let store = try makeTestStore("mcp-pi")
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r-\(UUID().uuidString)"))
        let workspace = try await store.upsert(Workspace(repoID: repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main"))
        let session = try await store.upsert(Session(workspaceID: workspace.id, model: "anthropic/claude-sonnet-4-5", effort: "", agentKind: .pi))
        let box = PiBox()
        let scratch = TestScratch.unique("mcp-pi-scratch")
        let runner = PiRunner(
            workspacePath: "/tmp/w", session: session, store: store, segmentID: try await activeSegmentID(store, session),
            bridge: BridgeHandle(attachment: Self.attachment, mcpConfigPath: nil), mcpServers: Self.servers, scratchBase: scratch,
            makeClient: { configuration in PiClient(configuration: configuration, makeProcess: box.factory) }
        )
        defer { runner.terminateNow() }
        try await runner.send("hello")
        let launch = box.process.launch
        let index = try #require(launch.arguments.firstIndex(of: "-e"))
        let path = launch.arguments[index + 1]
        #expect(path.hasPrefix(AgentScratchDirectory.path(in: scratch)))
        let text = try String(contentsOfFile: path, encoding: .utf8)
        #expect(text == PiSessionExtension.build(gateway: nil, bridge: Self.attachment, servers: Self.servers)?.text)
        #expect(launch.environment["UD_BRIDGE_TOKEN"] == "tok")
        #expect(launch.environment["UPLINKDEV_MCP_SECRET_1"] == "sk-1")
        #expect(!launch.arguments.joined(separator: " ").contains("sk-1"))
    }

    @Test("the built-in agent connects stdio and HTTP and leaves SSE out")
    func native() {
        let built = MCPInjection.native(servers: Self.servers)
        #expect(built.servers.map(\.name) == ["files", "docs"])
        #expect(built.skipped == [MCPSkip(server: "legacy", harness: .native, reason: "speaks stdio and streamable HTTP only.")])
    }

    @Test("a chat's runner is rebuilt when its set of servers changes")
    func fingerprint() {
        let session = Session(workspaceID: nil, model: "opus", effort: "", agentKind: .claudeCode)
        let segment = SessionSegmentID("seg")
        let none = AgentRunnerFingerprint(session: session, account: nil, orchestrates: false, segment: segment)
        let some = AgentRunnerFingerprint(session: session, account: nil, orchestrates: false, segment: segment, mcpServers: Self.servers)
        let fewer = AgentRunnerFingerprint(
            session: session, account: nil, orchestrates: false, segment: segment, mcpServers: Array(Self.servers.prefix(1))
        )
        #expect(none != some)
        #expect(some != fewer)
        #expect(some == AgentRunnerFingerprint(session: session, account: nil, orchestrates: false, segment: segment, mcpServers: Self.servers))
    }

    @Test("every harness is assigned its rules")
    func harnesses() {
        #expect(MCPHarness.harness(for: .cursor) == .claudeCode)
        #expect(MCPHarness.harness(for: .kilo) == .acp)
        #expect(MCPHarness.harness(for: .pi) == .pi)
        #expect(MCPHarness.harness(for: .native) == .native)
        #expect(MCPHarness.harness(for: .codex) == .codex)
    }
}
