import Foundation
import Testing
@testable import Core

@Suite("workspace_ports and diagnostics_memory", .tags(.persistence, .security), .scratchDirectory)
struct DiagnosticsToolTests {
    struct World {
        let store: Store
        let mine: Workspace
        let other: Workspace
        var caller: BridgeIdentity { BridgeIdentity(sessionID: SessionID("s"), workspaceID: mine.id, role: .workspace) }
    }

    func world() async throws -> World {
        let store = try makeTestStore("diagnostics")
        let repo = try await store.upsert(Repo(name: "r", path: TestScratch.unique("diagnostics-repo")))
        let mine = try await store.upsert(Workspace(repoID: repo.id, name: "mine", branch: "a", path: "/w/mine", baseBranch: "main"))
        let other = try await store.upsert(Workspace(repoID: repo.id, name: "other", branch: "b", path: "/w/other", baseBranch: "main"))
        return World(store: store, mine: mine, other: other)
    }

    static func rows(_ world: World) -> [WorkspacePortRow] {
        [
            WorkspacePortRow(port: 3_000, address: "127.0.0.1", pid: 20, processName: "vite", workspaceID: world.mine.id, workspaceName: "mine", confidence: .workingDirectory),
            WorkspacePortRow(port: 3_001, address: "127.0.0.1", pid: 21, processName: "next", workspaceID: world.other.id, workspaceName: "other", confidence: .terminal),
            WorkspacePortRow(port: 5_432, address: "*", pid: 22, processName: "postgres"),
        ]
    }

    func ports(_ world: World) -> WorkspacePortsTool {
        let rows = Self.rows(world)
        return WorkspacePortsTool { _, _ in .success(rows) }
    }

    func call(_ tool: some BridgeToolHandling, _ arguments: [String: JSONValue], as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        await tool.call(MCPRequest(id: .integer(1), method: tool.tool.name, params: .object(arguments)), as: identity, store: store)
    }

    func listeners(_ result: BridgeToolResult) throws -> [JSONValue] {
        #expect(result.text.contains(BridgeUntrustedText.opening))
        let inside = try #require(BridgeWorkspaceQuote.json(inside: result.text))
        let json = try #require(JSONValue.parse(inside))
        return try #require(json["listeners"]?.arrayValue)
    }

    @Test("a workspace sees its own listeners and nobody else's")
    func workspaceSeesItsOwn() async throws {
        let world = try await world()
        let result = await call(ports(world), [:], as: world.caller, store: world.store)
        #expect(!result.isError)
        let found = try listeners(result)
        #expect(found.map { $0["port"]?.intValue } == [3_000])
        #expect(!result.text.contains("postgres"))
        let byName = await call(ports(world), ["workspace": .string("mine")], as: world.caller, store: world.store)
        #expect(try listeners(byName).count == 1)
    }

    @Test("a workspace cannot name another workspace, or ask for all")
    func workspaceCannotReach() async throws {
        let world = try await world()
        for arguments: [String: JSONValue] in [
            ["workspace": .string(world.other.id.rawValue)], ["workspace": .string("other")], ["all": .bool(true)],
        ] {
            let result = await call(ports(world), arguments, as: world.caller, store: world.store)
            #expect(result.isError, "\(arguments)")
            #expect(!result.text.contains("next"))
            #expect(!result.text.contains("postgres"))
        }
    }

    @Test("the owner reads one workspace, or every listener with all, and must say which")
    func ownerReach() async throws {
        let world = try await world()
        let one = await call(ports(world), ["workspace": .string("other")], as: .owner, store: world.store)
        #expect(try listeners(one).map { $0["process"]?.stringValue } == ["next"])
        let all = await call(ports(world), ["all": .bool(true)], as: .owner, store: world.store)
        #expect(try listeners(all).count == 3)
        #expect(all.text.contains("\"unattributed\" : 1"))
        let neither = await call(ports(world), [:], as: .owner, store: world.store)
        #expect(neither.isError)
        let both = await call(ports(world), ["all": .bool(true), "workspace": .string("mine")], as: .owner, store: world.store)
        #expect(both.isError)
        let unknown = await call(ports(world), ["workspace": .string("nowhere")], as: .owner, store: world.store)
        #expect(unknown.isError)
    }

    @Test("a failed scan answers with its sentence")
    func failedScan() async throws {
        let world = try await world()
        let tool = WorkspacePortsTool { _, _ in .failure(.listenersTimedOut) }
        let result = await call(tool, ["all": .bool(true)], as: .owner, store: world.store)
        #expect(result.isError)
        #expect(result.text == DiagnosticsTrouble.listenersTimedOut.sentence)
    }

    static func snapshot() -> MemorySnapshot {
        MemorySnapshot(
            app: MemoryProcess(pid: 1, name: "UplinkDev", footprint: 10), workspaces: [], unattributedAgents: [],
            unattributedAgentCount: 0, host: HostMemory(total: 100, free: 50, pressure: .normal), collectedAt: Date()
        )
    }

    @Test("diagnostics_memory is the owner's alone")
    func memoryIsOwnerOnly() async throws {
        let world = try await world()
        let tool = DiagnosticsMemoryTool { _, _, _ in .success(Self.snapshot()) }
        #expect(tool.roles == [.owner])
        #expect(BridgeToolbox.standard.handler(named: DiagnosticsMemoryTool.name, for: .workspace) == nil)
        #expect(BridgeToolbox.standard.handler(named: WorkspacePortsTool.name, for: .workspace) != nil)
        let refused = await call(tool, [:], as: world.caller, store: world.store)
        #expect(refused.isError)
        let answered = await call(tool, [:], as: .owner, store: world.store)
        #expect(!answered.isError)
        #expect(answered.text.contains("UplinkDev"))
        #expect(answered.text.contains(BridgeUntrustedText.opening))
    }

    @Test("top is a whole number in range and reaches the sampler")
    func memoryTop() async throws {
        let world = try await world()
        let asked = Box(0)
        let tool = DiagnosticsMemoryTool { _, _, top in
            asked.value = top
            return .success(Self.snapshot())
        }
        _ = await call(tool, ["top": .integer(3)], as: .owner, store: world.store)
        #expect(asked.value == 3)
        #expect(await call(tool, ["top": .integer(0)], as: .owner, store: world.store).isError)
        #expect(await call(tool, ["top": .integer(51)], as: .owner, store: world.store).isError)
        #expect(await call(tool, ["top": .string("x")], as: .owner, store: world.store).isError)
    }

    @Test("the command line verbs name the tools")
    func verbs() throws {
        let ports = try UplinkCommandParser.parse(["ports", "tidy-fjord"]).get()
        #expect(ports.command == .call(tool: "workspace_ports", tokens: ["tidy-fjord"], positional: ["workspace"]))
        let all = try UplinkCommandParser.parse(["ports", "--all"]).get()
        #expect(all.command == .call(tool: "workspace_ports", tokens: ["--all"], positional: ["workspace"]))
        let memory = try UplinkCommandParser.parse(["--json", "diagnostics", "memory"]).get()
        #expect(memory.json)
        #expect(memory.command == .call(tool: "diagnostics_memory", tokens: [], positional: []))
        let schema = WorkspacePortsTool().tool.inputSchema
        let built = try UplinkCommandArguments.build(tool: "workspace_ports", tokens: ["--all"], positional: ["workspace"], schema: schema).get()
        #expect(built["all"]?.boolValue == true)
    }
}
