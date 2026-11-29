import Foundation
import Synchronization
import Testing
@testable import Core

@Suite("The catalogue of MCP servers and plugins", .tags(.persistence, .security), .scratchDirectory)
struct CatalogueTests {
    static func sampleValues(for server: CatalogueServer) -> [String: String] {
        server.inputs.reduce(into: [:]) { values, input in
            switch input.kind {
            case .folder, .file: values[input.name] = "/tmp/sample"
            case .secret: values[input.name] = "s3"
            case .text: values[input.name] = "postgresql://user@localhost/db"
            }
        }
    }

    static func looksLikeASecret(_ text: String) -> Bool {
        let prefixes = ["ghp_", "github_pat_", "glpat-", "sk-", "xox", "lin_api_", "hf_", "sntrys_", "AKIA"]
        if prefixes.contains(where: text.contains) { return true }
        var run = 0
        for character in text {
            run = character.isLetter || character.isNumber ? run + 1 : 0
            if run >= 24 { return true }
        }
        return false
    }

    @Test("every entry is valid: unique ids, named inputs, https homepages, a command or an https address")
    func dataIsValid() throws {
        let ids = Catalogue.servers.map(\.id) + Catalogue.plugins.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Catalogue.servers.count >= 20)
        #expect(Set(Catalogue.servers.map(\.category)) == Set(CatalogueCategory.allCases))

        for server in Catalogue.servers {
            let id = server.id.rawValue
            #expect(MCPHubWording.isServerName(id) && !MCPHubWording.isReservedName(id), "\(id) is not a hub name")
            #expect(!server.name.isEmpty && !server.purpose.isEmpty, "\(id)")
            #expect(server.homepage.hasPrefix("https://") && server.verifiedAgainst.hasPrefix("https://"), "\(id)")
            let names = server.inputs.map(\.name)
            #expect(Set(names).count == names.count, "\(id) repeats an input")
            for input in server.inputs {
                #expect(!input.name.isEmpty && !input.label.isEmpty && !input.help.isEmpty, "\(id) has an unnamed input")
                #expect(!Self.looksLikeASecret(input.placeholder), "\(id).\(input.name) placeholder looks like a secret")
                if input.isSecret, case .argument = input.passing {
                    Issue.record("\(id).\(input.name) would put a secret in the arguments, which the settings keep")
                }
                if case .environment(let variable) = input.passing {
                    #expect(CustomAgentWording.isVariableName(variable), "\(id)")
                }
                if case .header(let header, _) = input.passing {
                    #expect(MCPHubWording.isHeaderName(header), "\(id)")
                }
            }
            switch server.launch {
            case .stdio(let command, let arguments):
                #expect(!command.isEmpty, "\(id)")
                let used = arguments.compactMap { argument -> String? in
                    if case .input(let name) = argument { return name }
                    return nil
                }
                let passedAsArgument = server.inputs.filter { $0.passing == .argument }
                #expect(Set(used) == Set(passedAsArgument.map(\.name)), "\(id) arguments and inputs disagree")
                let allRequired = passedAsArgument.allSatisfy { $0.isRequired }
                #expect(allRequired, "\(id) has an optional argument")
            case .http(let url), .sse(let url):
                let address = try #require(URL(string: url), "\(id)")
                #expect(address.scheme == "https" && address.host != nil, "\(id)")
                #expect(!server.inputs.contains { $0.passing == .argument }, "\(id)")
                #expect(!server.inputs.contains { if case .environment = $0.passing { true } else { false } }, "\(id)")
            }
            let draft = server.draft(Self.sampleValues(for: server), in: MCPHub())
            #expect(MCPHubWording.problems(with: draft.definition).isEmpty, "\(id): \(MCPHubWording.problems(with: draft.definition))")
            #expect(server.problems(with: Self.sampleValues(for: server)).isEmpty, "\(id)")
            #expect(!server.suits.isEmpty)
        }

        for plugin in Catalogue.plugins {
            let source = try #require(plugin.source, "\(plugin.id) is not a link the importer takes")
            #expect(source.isRepositoryRoot, "\(plugin.id)")
            #expect(plugin.verifiedAgainst.hasPrefix("https://"))
            #expect(!plugin.name.isEmpty && !plugin.purpose.isEmpty && !plugin.adds.isEmpty)
        }
    }

    @Test("a draft puts arguments in place, headers with their prefix, and leaves an empty optional out")
    func drafts() throws {
        let obsidian = try #require(Catalogue.server(CatalogueEntryID("obsidian")))
        let drawn = obsidian.draft(["vault": "  ~/Notes  "], in: MCPHub())
        #expect(drawn.definition.name == "obsidian")
        #expect(drawn.definition.transport == .stdio(
            command: "npx", arguments: ["@bitbonsai/mcpvault@latest", NSHomeDirectory() + "/Notes"], environment: [:]
        ))
        #expect(drawn.secretNames.isEmpty)
        #expect(obsidian.problems(with: [:]).count == 1)
        #expect(obsidian.problems(with: ["vault": "/v", "colour": "red"]).count == 1)

        let github = try #require(Catalogue.server(CatalogueEntryID("github")))
        let taken = MCPHub(servers: [MCPServerDefinition(name: "github", transport: .stdio(command: "x", arguments: [], environment: [:]))])
        let remote = github.draft(["token": "abc"], in: taken)
        #expect(remote.definition.name == "github-2")
        #expect(remote.definition.transport == .http(url: "https://api.githubcopilot.com/mcp/", headers: ["Authorization": "Bearer abc"]))
        #expect(remote.secretNames == ["Authorization"])

        let context7 = try #require(Catalogue.server(CatalogueEntryID("context7")))
        #expect(context7.draft(["api_key": "  "], in: MCPHub()).definition.transport.values.isEmpty)
        #expect(context7.problems(with: [:]).isEmpty)
    }

    @Test("the Obsidian vault is suggested from Obsidian's own list, the open one first")
    func vaults() throws {
        let json = #"{"vaults":{"a":{"path":"/v/old","ts":1},"b":{"path":"/v/open","ts":0,"open":true},"c":{"path":"/v/new","ts":5}}}"#
        #expect(ObsidianVaults.paths(in: Data(json.utf8)) == ["/v/open", "/v/new", "/v/old"])
        #expect(ObsidianVaults.paths(in: Data("{}".utf8)).isEmpty)
        let home = TestScratch.unique("obsidian-home")
        let file = (home as NSString).appendingPathComponent(ObsidianVaults.relativePath)
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try json.write(toFile: file, atomically: true, encoding: .utf8)
        let obsidian = try #require(Catalogue.server(CatalogueEntryID("obsidian")))
        #expect(obsidian.suggested(home: home) == ["vault": "/v/open"])
    }

    @Test("adding keeps the secret in the keychain and out of the hub's JSON, and can switch it on in one workspace")
    func addingKeepsSecretsOut() async throws {
        let store = try makeTestStore("catalogue-add")
        let secrets = GatewaySecrets.inMemory()
        let github = try #require(Catalogue.server(CatalogueEntryID("github")))
        let workspace = WorkspaceID("w1")
        let added = try await CatalogueServerAdd.add(
            github, inputs: ["token": "tok-value-1"], everywhere: false, workspace: workspace, store: store, secrets: secrets
        ).get()

        let raw = try #require(try await store.setting(MCPHub.key))
        #expect(!raw.contains("tok-value-1"))
        #expect(raw.contains("keychain:" + added.secretReference(for: "Authorization")))
        #expect(secrets.read(added.secretReference(for: "Authorization")) == "Bearer tok-value-1")
        #expect(!added.isEnabled)
        let selection = await MCPWorkspaceSelection.load(for: workspace, from: store)
        #expect(selection.uses(added))
        #expect(await MCPHub.load(from: store).servers.map(\.name) == ["github"])

        let again = try await CatalogueServerAdd.add(
            github, inputs: ["token": "tok-value-2"], everywhere: true, workspace: nil, store: store, secrets: secrets
        ).get()
        #expect(again.name == "github-2")
        #expect(again.isEnabled)

        let refused = await CatalogueServerAdd.add(github, inputs: [:], everywhere: true, workspace: nil, store: store, secrets: secrets)
        guard case .failure(.problems) = refused else {
            Issue.record("a missing token was accepted")
            return
        }
    }

    @Test("an entry already in the hub, or a plugin already imported, shows as added")
    func alreadyAdded() throws {
        let deepwiki = try #require(Catalogue.server(CatalogueEntryID("deepwiki")))
        let filesystem = try #require(Catalogue.server(CatalogueEntryID("filesystem")))
        let hub = MCPHub(servers: [
            MCPServerDefinition(name: "wiki", transport: .http(url: "https://MCP.deepwiki.com/mcp/", headers: [:])),
            MCPServerDefinition(name: "fs", transport: .stdio(command: "npx", arguments: ["-y", "other-server", "/x"], environment: [:])),
        ])
        #expect(Catalogue.isAdded(deepwiki, in: hub))
        #expect(!Catalogue.isAdded(filesystem, in: hub))
        let withFilesystem = MCPHub(servers: [filesystem.draft(["folder": "/x"], in: MCPHub()).definition])
        #expect(Catalogue.isAdded(filesystem, in: withFilesystem))

        let skills = try #require(Catalogue.plugin(CatalogueEntryID("anthropic-skills")))
        var manifest = SkillImportManifest()
        #expect(!Catalogue.isAdded(skills, in: manifest))
        manifest.save(SkillImportRecord(key: "document-skills@x", name: "document-skills", source: "github.com/anthropics/skills"))
        #expect(Catalogue.isAdded(skills, in: manifest))
    }

    @Test("catalogue_list is for both roles, catalogue_add is the owner's, and a workspace is told to suggest instead")
    func roles() async throws {
        let store = try makeTestStore("catalogue-roles")
        let repo = try await store.upsert(Repo(name: "r", path: TestScratch.unique("catalogue-repo")))
        let workspace = try await store.upsert(Workspace(repoID: repo.id, name: "w", branch: "b", path: "/w", baseBranch: "main"))
        let session = try await store.upsert(Session(workspaceID: workspace.id))
        let agent = BridgeIdentity(sessionID: session.id, workspaceID: workspace.id, role: .workspace)
        let secrets = GatewaySecrets.inMemory()

        #expect(CatalogueListTool().roles == [.workspace, .owner])
        #expect(CatalogueAddTool(secrets: secrets).roles == [.owner])
        #expect(BridgeToolbox.standard.handler(named: CatalogueAddTool.name, for: .workspace) == nil)
        #expect(BridgeToolbox.standard.handler(named: CatalogueListTool.name, for: .workspace) != nil)

        let toolbox = BridgeToolbox(handlers: [CatalogueListTool(), CatalogueAddTool(secrets: secrets)])
        let dispatch = BridgeDispatch(store: store, identity: agent, toolbox: toolbox)
        let listed = await dispatch.respond(to: MCPRequest(id: .integer(1), method: "tools/list"))?.line() ?? ""
        #expect(listed.contains(CatalogueListTool.name))
        #expect(!listed.contains(CatalogueAddTool.name))
        let called = await dispatch.respond(to: MCPRequest(
            id: .integer(2), method: "tools/call",
            params: .object(["name": .string(CatalogueAddTool.name), "arguments": .object(["id": .string("deepwiki")])])
        ))
        let answer = try #require(called?.line())
        #expect(answer.contains("work_suggest"))
        #expect(answer.contains(#""isError":true"#))
        let direct = await CatalogueAddTool(secrets: secrets).call(
            MCPRequest(id: .integer(3), method: CatalogueAddTool.name, params: .object(["id": .string("deepwiki")])),
            as: agent, store: store
        )
        #expect(direct.isError && direct.text.contains("work_suggest"))
        #expect(await MCPHub.load(from: store).servers.isEmpty)

        let workspaceList = await CatalogueListTool().call(
            MCPRequest(id: .integer(4), method: CatalogueListTool.name, params: .object(["category": .string("documentation")])),
            as: agent, store: store
        )
        let json = try #require(JSONValue.parse(workspaceList.text))
        #expect(json["servers"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["context7", "deepwiki", "cloudflare-docs"])
        #expect(json["plugins"] == nil)
        #expect(json["adding"]?.stringValue?.contains("work_suggest") == true)
    }

    @Test("the owner adds a server through catalogue_add, and an unknown id or a bad input is refused")
    func ownerAdds() async throws {
        let store = try makeTestStore("catalogue-owner")
        let tool = CatalogueAddTool(secrets: .inMemory())
        func call(_ arguments: [String: JSONValue]) async -> BridgeToolResult {
            await tool.call(MCPRequest(id: .integer(1), method: CatalogueAddTool.name, params: .object(arguments)), as: .owner, store: store)
        }
        let added = await call(["id": .string("filesystem"), "input": .array([.string("folder=/tmp/x=y")])])
        #expect(!added.isError)
        #expect(added.text.contains("\"command\""))
        let server = try #require(await MCPHub.load(from: store).servers.first)
        #expect(server.transport == .stdio(
            command: "npx", arguments: ["-y", "@modelcontextprotocol/server-filesystem", "/tmp/x=y"], environment: [:]
        ))
        let remote = await call(["id": .string("deepwiki")])
        #expect(remote.text.contains("remote_address"))
        #expect(await call(["id": .string("nothing-here")]).isError)
        #expect(await call(["id": .string("filesystem")]).isError)
        #expect(await call(["id": .string("filesystem"), "input": .array([.string("novalue")])]).isError)
        let twice = await call(["id": .string("filesystem"), "input": .array([.string("folder=/a"), .string("folder=/b")])])
        #expect(twice.isError && twice.text.contains("twice"))

        let listed = await CatalogueListTool().call(
            MCPRequest(id: .integer(2), method: CatalogueListTool.name, params: .object(["search": .string("deepwiki")])),
            as: .owner, store: store
        )
        let json = try #require(JSONValue.parse(listed.text))
        #expect(json["servers"]?.arrayValue?.first?["added"] == .bool(true))
    }

    @Test("a plugin is previewed without installing, and installed only when confirmed")
    func pluginPreviewThenInstall() async throws {
        let store = try makeTestStore("catalogue-plugin")
        let support = TestScratch.unique("catalogue-support")
        let home = TestScratch.unique("catalogue-home")
        let clones = Mutex(0)
        let fetch = PluginFetch(supportDirectory: support, run: { process in
            clones.withLock { $0 += 1 }
            try Self.marketplace(at: try #require(process.arguments.last))
            return ShellResult(status: 0, stdout: "", stderr: "")
        }, path: "/usr/bin:/bin")
        let adder = CataloguePluginAdd(
            fetch: fetch,
            importer: PluginImport(
                share: PluginShare(home: home, secrets: .inMemory()),
                claude: ClaudePluginInstall(run: { _ in throw CancellationError() }, cwd: support, base: [:])
            ),
            account: nil
        )
        let tool = CatalogueAddTool(secrets: .inMemory()) { _ in adder }
        func call(_ arguments: [String: JSONValue]) async -> BridgeToolResult {
            await tool.call(MCPRequest(id: .integer(1), method: CatalogueAddTool.name, params: .object(arguments)), as: .owner, store: store)
        }

        let preview = await call(["id": .string("anthropic-skills")])
        #expect(!preview.isError)
        #expect(preview.text.contains(BridgeUntrustedText.opening))
        let inside = try #require(BridgeWorkspaceQuote.json(inside: preview.text))
        let json = try #require(JSONValue.parse(inside))
        let plugins = try #require(json["plugins"]?.arrayValue)
        #expect(plugins.map { $0["name"]?.stringValue } == ["document-skills", "example-skills"])
        #expect(plugins[0]["skills"] == .array([.string("pdf")]))
        #expect(!FileManager.default.fileExists(atPath: home + "/.agents/skills"))
        #expect(await SkillImportManifest.load(from: store).records.isEmpty)

        #expect(await call(["id": .string("anthropic-skills"), "confirm": .bool(true), "share": .bool(true)]).isError)
        let installed = await call([
            "id": .string("anthropic-skills"), "confirm": .bool(true), "share": .bool(true), "plugin": .string("document-skills"),
        ])
        #expect(!installed.isError, "\(installed.text)")
        #expect(FileManager.default.fileExists(atPath: home + "/.agents/skills/document-skills-pdf/SKILL.md"))
        #expect(!FileManager.default.fileExists(atPath: home + "/.agents/skills/document-skills-canvas"))
        #expect(await SkillImportManifest.load(from: store).records.map(\.source) == ["github.com/anthropics/skills"])
        #expect(clones.withLock { $0 } == 3)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: support + "/plugin-imports"))?.isEmpty ?? true)
    }

    static func marketplace(at root: String) throws {
        let files = [
            ".claude-plugin/marketplace.json": #"""
            {"name": "anthropic-agent-skills", "plugins": [
              {"name": "document-skills", "source": "./", "strict": false, "skills": ["./skills/pdf"]},
              {"name": "example-skills", "source": "./", "strict": false, "skills": ["./skills/canvas"]}
            ]}
            """#,
            "skills/pdf/SKILL.md": "---\nname: pdf\ndescription: PDF files\n---\nRead PDFs.\n",
            "skills/canvas/SKILL.md": "---\nname: canvas\ndescription: Drawing\n---\nDraw.\n",
        ]
        for (path, text) in files {
            let file = (root as NSString).appendingPathComponent(path)
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: file, atomically: true, encoding: .utf8)
        }
    }

    @Test("the command line verbs name the tools and carry each input")
    func verbs() throws {
        let list = try UplinkCommandParser.parse(["catalogue", "list", "--category", "data"]).get()
        #expect(list.command == .call(tool: "catalogue_list", tokens: ["--category", "data"], positional: []))
        let add = try UplinkCommandParser.parse(["catalogue", "add", "obsidian", "--input", "vault=/v"]).get()
        #expect(add.command == .call(tool: "catalogue_add", tokens: ["obsidian", "--input", "vault=/v"], positional: ["id"]))
        let built = try UplinkCommandArguments.build(
            tool: "catalogue_add", tokens: ["obsidian", "--input", "vault=/v", "--input=token=t", "--workspace", "w"],
            positional: ["id"], schema: CatalogueAddTool().tool.inputSchema
        ).get()
        #expect(built["id"]?.stringValue == "obsidian")
        #expect(built["input"] == .array([.string("vault=/v"), .string("token=t")]))
        #expect(built["workspace"]?.stringValue == "w")
        let filtered = try UplinkCommandArguments.build(
            tool: "catalogue_list", tokens: ["--category", "data"], positional: [], schema: CatalogueListTool().tool.inputSchema
        ).get()
        #expect(filtered["category"]?.stringValue == "data")
    }
}
