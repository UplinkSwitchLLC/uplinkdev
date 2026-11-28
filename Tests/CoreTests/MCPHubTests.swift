import Foundation
import Testing
@testable import Core

@Suite("MCP hub: the list, its validation and where it is kept", .scratchDirectory)
struct MCPHubTests {
    private static func stdio(_ name: String, id: String = "s1", enabled: Bool = true, env: [String: String] = [:]) -> MCPServerDefinition {
        MCPServerDefinition(
            id: MCPServerID(id), name: name,
            transport: .stdio(command: "npx", arguments: ["-y", "fs"], environment: env), isEnabled: enabled
        )
    }

    @Test("a good server has no problems, and every bad field is a sentence")
    func validation() {
        let hub = MCPHub(servers: [Self.stdio("files")])
        #expect(hub.problems(with: Self.stdio("files", id: "s1")).isEmpty)
        #expect(hub.problems(with: Self.stdio("")) == ["Give the server a name."])
        #expect(hub.problems(with: Self.stdio("my server")) == ["my server may hold only letters, digits, - and _."])
        for reserved in ["uplinkdev-workspace-bridge", "uplinkdev", "uplinkdev-dev", "UplinkDev_unbundled"] {
            #expect(hub.problems(with: Self.stdio(reserved)) == ["\(reserved) is kept for UplinkDev's own bridge. Choose another name."])
        }
        #expect(hub.problems(with: Self.stdio("Files", id: "s2")) == ["Another server is already called Files."])
        #expect(hub.problems(with: Self.stdio("fi_les", id: "s2")).isEmpty)
        let dashed = MCPHub(servers: [Self.stdio("my-files")])
        #expect(dashed.problems(with: Self.stdio("my_files", id: "s2")) == ["Another server is already called my_files."])

        let noCommand = MCPServerDefinition(name: "x", transport: .stdio(command: " ", arguments: [], environment: ["1BAD": "v"]))
        #expect(hub.problems(with: noCommand) == [
            "Name the command that starts the server.", "1BAD is not an environment variable name.",
        ])
        let badURL = MCPServerDefinition(name: "x", transport: .http(url: "ftp://x", headers: ["Bad Header": "v", "Authorization": "keychain:"]))
        #expect(hub.problems(with: badURL) == [
            "ftp://x is not an http or https address.", "Bad Header is not a header name.",
            "Authorization names the keychain but no reference after keychain:.",
        ])
        let noURL = MCPServerDefinition(name: "x", transport: .sse(url: "", headers: [:]))
        #expect(hub.problems(with: noURL) == ["Give the server's address."])
    }

    @Test("the list is kept as JSON under mcp.servers and read back the same")
    func persistence() async throws {
        let store = try makeTestStore("mcp-hub")
        #expect(await MCPHub.load(from: store) == MCPHub())
        var hub = MCPHub()
        hub.save(Self.stdio("files", env: ["API_KEY": "keychain:mcp.s1.env.API_KEY"]))
        hub.save(MCPServerDefinition(
            id: MCPServerID("s2"), name: "docs", transport: .http(url: "https://d.example/mcp", headers: ["X-Team": "a"]), isEnabled: false
        ))
        try await hub.save(to: store)
        #expect(try await store.setting(MCPHub.key)?.contains(#""name":"docs""#) == true)
        #expect(await MCPHub.load(from: store) == hub)

        hub.delete(id: MCPServerID("s1"))
        hub.delete(id: MCPServerID("s2"))
        try await hub.save(to: store)
        #expect(try await store.setting(MCPHub.key) == nil)
        #expect(MCPHub.decode("not json") == MCPHub())
    }

    @Test("a workspace uses every enabled server unless it switches one off, and may switch on one that is off")
    func workspaceResolution() async throws {
        let on = Self.stdio("on", id: "a")
        let off = Self.stdio("off", id: "b", enabled: false)
        let hub = MCPHub(servers: [on, off])
        let plain = MCPWorkspaceSelection()
        #expect(hub.servers(applying: plain).map(\.name) == ["on"])

        let flipped = plain.setting(on, on: false).setting(off, on: true)
        #expect(flipped.switchedOff == [on.id])
        #expect(flipped.switchedOn == [off.id])
        #expect(hub.servers(applying: flipped).map(\.name) == ["off"])

        let back = flipped.setting(on, on: true).setting(off, on: false)
        #expect(back.isEmpty)
        #expect(back.encoded() == nil)

        let store = try makeTestStore("mcp-selection")
        try await hub.save(to: store)
        let workspace = WorkspaceID("w1")
        try await flipped.save(for: workspace, to: store)
        #expect(MCPWorkspaceSelection.key(for: workspace) == "mcp.workspace.w1")
        #expect(try await store.setting("mcp.workspace.w1") == #"{"switchedOff":["a"],"switchedOn":["b"]}"#)
        #expect(await MCPHub.servers(for: workspace, in: store).map(\.name) == ["off"])
        #expect(await MCPHub.servers(for: WorkspaceID("other"), in: store).map(\.name) == ["on"])
        #expect(await MCPHub.servers(for: nil, in: store).map(\.name) == ["on"])
    }

    @Test("a server with a problem is never handed to an agent")
    func invalidLeftOut() {
        let hub = MCPHub(servers: [Self.stdio("uplinkdev", id: "a"), Self.stdio("ok", id: "b")])
        #expect(hub.servers(applying: MCPWorkspaceSelection()).map(\.name) == ["ok"])
    }

    @Test("a keychain reference resolves only at launch, and a missing secret is left out rather than sent empty")
    func resolution() throws {
        let secrets = GatewaySecrets.inMemory(["mcp.s1.env.API_KEY": "sk-1"])
        let server = Self.stdio("files", env: [
            "API_KEY": "keychain:mcp.s1.env.API_KEY", "GONE": "keychain:mcp.s1.env.GONE", "LOG": "debug",
        ])
        let launch = MCPServerLaunch.resolve(server, secrets: secrets)
        #expect(launch == MCPServerLaunch(name: "files", transport: .stdio(command: "npx", arguments: ["-y", "fs"], environment: [
            MCPLaunchValue(name: "API_KEY", value: "sk-1", isSecret: true),
            MCPLaunchValue(name: "LOG", value: "debug"),
        ])))
    }

    @Test("storing a secret writes the keychain and keeps only the reference, and deleting forgets it")
    func secrets() throws {
        let secrets = GatewaySecrets.inMemory()
        let server = try Self.stdio("files").storingSecret("sk-1", as: "API_KEY", in: secrets)
        #expect(server.transport.values == ["API_KEY": "keychain:mcp.s1.env.API_KEY"])
        #expect(secrets.read("mcp.s1.env.API_KEY") == "sk-1")
        try server.forgettingSecrets(in: secrets)
        #expect(secrets.read("mcp.s1.env.API_KEY") == nil)
        let header = try MCPServerDefinition(id: MCPServerID("h"), name: "d", transport: .http(url: "https://d", headers: [:]))
            .storingSecret("Bearer x", as: "Authorization", in: secrets)
        #expect(header.transport.values == ["Authorization": "keychain:mcp.h.header.Authorization"])
    }

    @Test("the editor's draft keeps arguments it was not asked to change, and splits typed ones on spaces")
    func draft() {
        let server = MCPServerDefinition(
            id: MCPServerID("d"), name: "x", transport: .stdio(command: "run", arguments: ["a b", "c"], environment: [:])
        )
        var draft = MCPServerDraft(server: server)
        #expect(draft.server(values: [:]) == server)
        draft.argumentsText = "one two"
        #expect(draft.arguments == ["one", "two"])
        draft.kind = .http
        draft.url = " https://h/mcp "
        #expect(draft.server(values: ["A": "b"]).transport == .http(url: "https://h/mcp", headers: ["A": "b"]))
    }

    @Test("Settings says which harness leaves a server out and why")
    func predictedSkips() {
        let stdio = Self.stdio("files")
        #expect(MCPHarness.predictedSkips(for: stdio).isEmpty)
        #expect(MCPHubWording.skipLine([]) == nil)
        let http = MCPServerDefinition(name: "docs", transport: .http(url: "https://d", headers: [:]))
        #expect(MCPHarness.predictedSkips(for: http).map(\.harness) == [.acp])
        let sse = MCPServerDefinition(name: "old", transport: .sse(url: "https://d", headers: [:]))
        #expect(MCPHarness.predictedSkips(for: sse).map(\.harness) == [.codex, .acp, .pi, .native])
        #expect(MCPHubWording.skipLine(MCPHarness.predictedSkips(for: http))
            == "Not every agent gets it. ACP agents get it only when the agent says it takes HTTP servers.")
    }
}
