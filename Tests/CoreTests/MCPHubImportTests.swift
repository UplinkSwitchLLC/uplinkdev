import Foundation
import Testing
@testable import Core

@Suite("MCP hub: importing what the agents already have", .scratchDirectory)
struct MCPHubImportTests {
    private static let claudeJSON = #"""
    {"numStartups": 4, "mcpServers": {
      "github": {"type": "stdio", "command": "npx", "args": ["-y", "gh"], "env": {"GITHUB_TOKEN": "ghp_1", "LOG": "info"}},
      "sentry": {"type": "http", "url": "https://mcp.sentry.dev/mcp", "headers": {"Authorization": "Bearer s"}},
      "old": {"type": "sse", "url": "https://old.example/sse"}
    }, "projects": {"/h/code/app": {"mcpServers": {"local": {"command": "./serve"}}}, "/h/code/none": {}}}
    """#

    private static let codexTOML = """
    model = "o3"

    [mcp_servers.files]
    command = "npx"
    args = ["-y", "fs"]
    env = { API_KEY = "k-1" }

    [mcp_servers.remote]
    url = "https://r.example/mcp"
    http_headers = { "X-Team" = "a" }
    enabled = false

    [profiles.fast]
    model = "o4"
    """

    private static let openCodeJSONC = """
    {
      // the servers
      "mcp": {
        "fs": { "type": "local", "command": ["bunx", "fs", "--root=/x"], "environment": { "SECRET_THING": "s" }, },
        /* remote one */
        "hosted": { "type": "remote", "url": "https://h.example/mcp?a=1//2", "headers": { "X-Api-Key": "xk" }, "enabled": false },
      },
    }
    """

    @Test("~/.claude.json gives its top-level servers and each project's, named by where they came from")
    func claude() {
        let found = MCPServerImport.fromClaudeJSON(Self.claudeJSON, path: "/h/.claude.json", home: "/h")
        #expect(found.map(\.name) == ["github", "old", "sentry", "local"])
        #expect(found[0].transport == .stdio(command: "npx", arguments: ["-y", "gh"], environment: ["GITHUB_TOKEN": "ghp_1", "LOG": "info"]))
        #expect(found[1].transport == .sse(url: "https://old.example/sse", headers: [:]))
        #expect(found[2].transport == .http(url: "https://mcp.sentry.dev/mcp", headers: ["Authorization": "Bearer s"]))
        #expect(found[3].origin.label == "~/.claude.json, project ~/code/app")
        #expect(found[0].secretNames == ["GITHUB_TOKEN"])
        #expect(found[2].secretNames == ["Authorization"])
    }

    @Test("a project's .mcp.json and Pi's mcp.json share Claude's shape")
    func mcpServersFiles() {
        let text = #"{"mcpServers":{"pi-docs":{"url":"https://d.example/mcp","headers":{"Authorization":"Bearer ${T}"},"enabled":false}}}"#
        let found = MCPServerImport.fromMCPServers(text, origin: MCPImportOrigin(label: "~/.pi/agent/mcp.json", path: "/p"))
        #expect(found == [MCPServerCandidate(
            origin: MCPImportOrigin(label: "~/.pi/agent/mcp.json", path: "/p"), name: "pi-docs",
            transport: .http(url: "https://d.example/mcp", headers: ["Authorization": "Bearer ${T}"]), isEnabled: false
        )])
    }

    @Test("Codex's mcp_servers tables are read from config.toml, and a file the parser refuses still gives its servers")
    func codex() {
        let origin = MCPImportOrigin(label: "~/.codex/config.toml", path: "/c")
        let found = MCPServerImport.fromCodexTOML(Self.codexTOML, origin: origin)
        #expect(found.map(\.name) == ["files", "remote"])
        #expect(found[0].transport == .stdio(command: "npx", arguments: ["-y", "fs"], environment: ["API_KEY": "k-1"]))
        #expect(found[1].transport == .http(url: "https://r.example/mcp", headers: ["X-Team": "a"]))
        #expect(found[1].isEnabled == false)

        let broken = "this is = = not toml\n" + Self.codexTOML
        #expect(MCPServerImport.fromCodexTOML(broken, origin: origin) == found)
    }

    @Test("Kilo's and OpenCode's mcp sections are read through comments and trailing commas")
    func openCode() {
        let origin = MCPImportOrigin(label: "~/.config/kilo/kilo.jsonc", path: "/k")
        let found = MCPServerImport.fromOpenCode(Self.openCodeJSONC, origin: origin)
        #expect(found.map(\.name) == ["fs", "hosted"])
        #expect(found[0].transport == .stdio(command: "bunx", arguments: ["fs", "--root=/x"], environment: ["SECRET_THING": "s"]))
        #expect(found[1].transport == .http(url: "https://h.example/mcp?a=1//2", headers: ["X-Api-Key": "xk"]))
        #expect(found[1].isEnabled == false)
        #expect(found[0].secretNames == ["SECRET_THING"])
        #expect(found[1].secretNames == ["X-Api-Key"])
        #expect(MCPServerImport.withoutJSONComments(#"{"a": "x // y", "b": [1,],}"#) == #"{"a": "x // y", "b": [1]}"#)
    }

    @Test("every source is found under a scratch home, and nothing else is read")
    func scratchHome() throws {
        let home = TestScratch.unique("mcp-home")
        let project = TestScratch.unique("mcp-project")
        let files: [(String, String)] = [
            ((home as NSString).appendingPathComponent(".claude.json"), Self.claudeJSON),
            ((home as NSString).appendingPathComponent(".codex/config.toml"), Self.codexTOML),
            ((home as NSString).appendingPathComponent(".pi/agent/mcp.json"), #"{"mcpServers":{"pi":{"command":"p"}}}"#),
            ((home as NSString).appendingPathComponent(".config/kilo/kilo.jsonc"), Self.openCodeJSONC),
            ((home as NSString).appendingPathComponent(".config/opencode/opencode.json"), #"{"mcp":{"oc":{"type":"local","command":["oc"]}}}"#),
            ((project as NSString).appendingPathComponent(".mcp.json"), #"{"mcpServers":{"proj":{"command":"q"}}}"#),
        ]
        for (path, text) in files {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        let found = MCPServerImport.candidates(home: home, projects: [project])
        #expect(found.map(\.name) == ["github", "old", "sentry", "local", "proj", "files", "remote", "pi", "fs", "hosted", "oc"])
        #expect(Set(found.map(\.origin.label)) == [
            "~/.claude.json", "~/.claude.json, project /h/code/app", (project as NSString).lastPathComponent + "/.mcp.json",
            "~/.codex/config.toml", "~/.pi/agent/mcp.json", "~/.config/kilo/kilo.jsonc", "~/.config/opencode/opencode.json",
        ])
        #expect(MCPServerImport.candidates(home: TestScratch.unique("empty-home")).isEmpty)
    }

    @Test("importing moves every secret-looking value into the keychain and keeps the rest, under a free name")
    func importMovesSecrets() throws {
        let secrets = GatewaySecrets.inMemory()
        let found = MCPServerImport.fromClaudeJSON(Self.claudeJSON, path: "/h/.claude.json", home: "/h")
        let existing = MCPHub(servers: [MCPServerDefinition(name: "github", transport: .stdio(command: "x", arguments: [], environment: [:]))])
        let hub = try MCPServerImport.importing([found[0], found[2]], into: existing, secrets: secrets)
        #expect(hub.servers.map(\.name) == ["github", "github-2", "sentry"])
        let github = hub.servers[1]
        let token = try #require(github.transport.values["GITHUB_TOKEN"])
        #expect(token == "keychain:" + github.secretReference(for: "GITHUB_TOKEN"))
        #expect(token.hasPrefix("keychain:mcp."))
        #expect(github.transport.values["LOG"] == "info")
        #expect(secrets.read(github.secretReference(for: "GITHUB_TOKEN")) == "ghp_1")
        let sentry = hub.servers[2]
        #expect(sentry.transport.values["Authorization"] == "keychain:" + sentry.secretReference(for: "Authorization"))
        #expect(secrets.read(sentry.secretReference(for: "Authorization")) == "Bearer s")
        #expect(hub.problems.isEmpty)
    }

    @Test("a name the hub cannot take is made into one it can")
    func freeNames() {
        let hub = MCPHub()
        #expect(MCPServerImport.freeName(for: "my server.v2", in: hub) == "my-server-v2")
        #expect(MCPServerImport.freeName(for: "uplinkdev", in: hub) == "imported-uplinkdev")
        #expect(MCPServerImport.freeName(for: "", in: hub) == "server")
    }

    @Test("what counts as a secret")
    func secretRule() {
        #expect(MCPServerImport.looksSecret("Authorization", in: .http))
        #expect(MCPServerImport.looksSecret("authorization", in: .sse))
        #expect(MCPServerImport.looksSecret("OPENAI_API_KEY", in: .stdio))
        #expect(MCPServerImport.looksSecret("github_token", in: .stdio))
        #expect(MCPServerImport.looksSecret("CLIENT_SECRET", in: .stdio))
        #expect(!MCPServerImport.looksSecret("LOG_LEVEL", in: .stdio))
        #expect(!MCPServerImport.looksSecret("Authorization", in: .stdio))
    }
}
