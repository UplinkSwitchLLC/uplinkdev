import Foundation
import Testing
@testable import Core

@Suite("reference tools", .tags(.persistence), .scratchDirectory)
struct ReferenceToolTests {
    private static let link = "https://gitlab.com/uplinkswitch/uplinkdev/-/merge_requests/12"

    private func json(_ result: BridgeToolResult) throws -> JSONValue {
        let text = BridgeWorkspaceQuote.json(inside: result.text) ?? result.text
        return try #require(JSONValue.parse(text))
    }

    private func call(
        _ handler: any BridgeToolHandling, _ world: ProfileScopeWorld, as identity: BridgeIdentity,
        _ arguments: [String: JSONValue]
    ) async -> BridgeToolResult {
        await handler.call(world.request(handler.tool.name, arguments), as: identity, store: world.store)
    }

    @Test("all four are in the standard toolbox for both roles, answer for themselves, and list and find ask before crossing")
    func registration() {
        let names = ["reference_add", "reference_find", "reference_list", "reference_remove"]
        for role in BridgeRole.allCases {
            let served = Set(BridgeToolbox.standard.tools(for: role).map(\.name))
            #expect(Set(names).isSubset(of: served), "\(role)")
        }
        for name in names { #expect(BridgeToolApproval.selfApproved.contains(name)) }
        #expect(BridgeToolApproval.crossingTools.contains("reference_list"))
        #expect(BridgeToolApproval.crossingTools.contains("reference_find"))
    }

    @Test("a workspace agent adds to and removes from its own workspace, and a duplicate is a no-op")
    func ownWorkspace() async throws {
        let world = try await ProfileScopeWorld.make("refs-own")
        let added = await call(ReferenceAddTool(), world, as: world.homeAgent, ["reference": .string(Self.link)])
        #expect(!added.isError, "\(added.text)")
        let answer = try json(added)
        #expect(answer["added"] == .bool(true))
        #expect(answer["reference"]?["added_by"] == .string("agent"))

        let again = await call(ReferenceAddTool(), world, as: world.homeAgent, [
            "reference": .string(Self.link + "?tab=diffs"), "workspace": .string(world.homeWorkspace.id.rawValue),
        ])
        #expect(try json(again)["added"] == .bool(false))

        let listed = await call(ReferenceListTool(), world, as: world.homeAgent, [:])
        #expect(!listed.text.contains(BridgeUntrustedText.opening))
        #expect(try json(listed)["count"] == .integer(1))

        let removed = await call(ReferenceRemoveTool(), world, as: world.homeAgent, ["reference": .string(Self.link)])
        #expect(try json(removed)["removed"] == .bool(true))
        let absent = await call(ReferenceRemoveTool(), world, as: world.homeAgent, ["reference": .string(Self.link)])
        #expect(!absent.isError)
        #expect(try json(absent)["removed"] == .bool(false))
    }

    @Test("a workspace agent is refused on any other workspace, the same way whether or not it exists")
    func anotherWorkspace() async throws {
        let world = try await ProfileScopeWorld.make("refs-other")
        let neighbour = try await world.store.upsert(Workspace(
            repoID: world.homeProject.id, name: "Neighbour", branch: "n", path: TestScratch.unique("n"), baseBranch: "main"
        ))
        for tool in [ReferenceAddTool() as any BridgeToolHandling, ReferenceRemoveTool()] {
            let refused = await call(tool, world, as: world.homeAgent, [
                "reference": .string("KAN-1"), "workspace": .string(neighbour.id.rawValue),
            ])
            #expect(refused.isError)
            await world.expectSameAsInvented { given in
                await call(tool, world, as: world.homeAgent, ["reference": .string("KAN-1"), "workspace": .string(given)])
            }
        }
        #expect(await WorkspaceReferenceBook.stored(for: neighbour.id, in: world.store).isEmpty)
    }

    @Test("the owner changes any workspace in its profile and none in another")
    func owner() async throws {
        let world = try await ProfileScopeWorld.make("refs-owner")
        let added = await call(ReferenceAddTool(), world, as: .owner, [
            "reference": .string("kan-641"), "workspace": .string(world.homeWorkspace.id.rawValue),
        ])
        #expect(try json(added)["reference"]?["added_by"] == .string("owner"))
        let missing = await call(ReferenceAddTool(), world, as: .owner, ["reference": .string("kan-641")])
        #expect(missing.isError)
        await world.expectSameAsInvented { given in
            await call(ReferenceAddTool(), world, as: .owner, ["reference": .string("KAN-1"), "workspace": .string(given)])
        }
        #expect(await WorkspaceReferenceBook.stored(for: world.farWorkspace.id, in: world.store).isEmpty)
    }

    @Test("bad input is refused with a sentence")
    func validation() async throws {
        let world = try await ProfileScopeWorld.make("refs-input")
        for value: JSONValue in [.integer(3), .string("https://me:pw@github.com/o/r/pull/1"), .string("just words"), .string(String(repeating: "x", count: 2_001))] {
            let result = await call(ReferenceAddTool(), world, as: world.homeAgent, ["reference": value])
            #expect(result.isError, "\(value)")
        }
        #expect(await call(ReferenceAddTool(), world, as: world.homeAgent, [:]).isError)
        #expect(await call(ReferenceFindTool(), world, as: world.homeAgent, ["reference": .string("login page")]).isError)
    }

    @Test("reading another workspace's links is quoted as untrusted")
    func listQuoted() async throws {
        let world = try await ProfileScopeWorld.make("refs-quoted")
        let neighbour = try await world.store.upsert(Workspace(
            repoID: world.homeProject.id, name: "Neighbour", branch: "feat/SITES-4", path: TestScratch.unique("n"), baseBranch: "main"
        ))
        let listed = await call(ReferenceListTool(), world, as: world.homeAgent, ["workspace": .string(neighbour.id.rawValue)])
        #expect(listed.text.contains(BridgeUntrustedText.opening))
        #expect(try json(listed)["references"]?[0]?["inferred"] == .bool(true))
        let owner = await call(ReferenceListTool(), world, as: .owner, ["workspace": .string(neighbour.id.rawValue)])
        #expect(owner.text.contains(BridgeUntrustedText.opening))
        #expect(try json(owner)["count"] == .integer(1))
    }

    @Test("find stays in the caller's profile, and the owner reaches another only when it is open")
    func findScoping() async throws {
        let world = try await ProfileScopeWorld.make("refs-find")
        for workspace in [world.homeWorkspace, world.farWorkspace] {
            _ = try await WorkspaceReferenceBook.add(
                try WorkspaceReferenceParser.parse("KAN-641").get(), to: workspace.id, by: .owner, in: world.store
            )
        }
        _ = try await world.store.update(workspaceID: world.homeWorkspace.id) { $0.state = .archived }

        let fromAgent = await call(ReferenceFindTool(), world, as: world.homeAgent, ["reference": .string("kan-641")])
        #expect(fromAgent.text.contains(BridgeUntrustedText.opening))
        let rows = try json(fromAgent)["workspaces"]
        #expect(try json(fromAgent)["count"] == .integer(1))
        #expect(rows?[0]?["archived"] == .bool(true))
        #expect(!fromAgent.text.contains(ProfileScopeWorld.farWorkspaceName))

        let crossing = await call(ReferenceFindTool(), world, as: world.homeAgent, ["reference": .string("KAN-641"), "profile": .string("Akira")])
        #expect(crossing.isError)

        let shut = await call(ReferenceFindTool(), world, as: .owner, ["reference": .string("KAN-641"), "profile": .string("Akira")])
        #expect(shut.isError)
        try await ProfileBridgeSwitch.save(true, profile: world.akira, to: world.store)
        let open = await call(ReferenceFindTool(), world, as: .owner, ["reference": .string("KAN-641"), "profile": .string("Akira")])
        #expect(!open.isError, "\(open.text)")
        #expect(try json(open)["workspaces"]?[0]?["profile"] == .string("Akira"))
        #expect(open.text.contains(BridgeUntrustedText.opening))

        let own = await call(ReferenceFindTool(), world, as: .owner, ["reference": .string("KAN-641")])
        #expect(own.text.contains(BridgeUntrustedText.opening))
        #expect(try json(own)["count"] == .integer(1))
    }

    @Test("#N finds the workspace whose recorded request has that number on its own project")
    func findByNumber() async throws {
        let world = try await ProfileScopeWorld.make("refs-number")
        _ = try await world.store.update(workspaceID: world.homeWorkspace.id) { $0.pullRequestNumber = 12 }
        for query in ["!12", "https://gitlab.com/uplinkswitch/uplinkdev/-/merge_requests/12"] {
            let found = await Forge.$remoteOverride.withValue({ _ in "git@gitlab.com:uplinkswitch/uplinkdev.git" }) {
                await call(ReferenceFindTool(), world, as: .owner, ["reference": .string(query)])
            }
            #expect(try json(found)["workspaces"]?[0]?["workspace_id"] == .string(world.homeWorkspace.id.rawValue), "\(query)")
        }
    }

    @Test("the command line has a verb for each tool, with the workspace and the reference unnamed")
    func verbs() throws {
        let add = try UplinkCommandParser.parse(["cli", "ref", "add", "tidy-fjord", Self.link]).get()
        #expect(add.command == .call(tool: "reference_add", tokens: ["tidy-fjord", Self.link], positional: ["workspace", "reference"]))
        let find = try UplinkCommandParser.parse(["cli", "ref", "find", "KAN-641"]).get()
        #expect(find.command == .call(tool: "reference_find", tokens: ["KAN-641"], positional: ["reference"]))
        let list = try UplinkCommandParser.parse(["cli", "ref", "list", "tidy-fjord"]).get()
        #expect(list.command == .call(tool: "reference_list", tokens: ["tidy-fjord"], positional: ["workspace"]))
        let remove = try UplinkCommandParser.parse(["cli", "ref", "rm", "tidy-fjord", "KAN-641"]).get()
        #expect(remove.command == .call(tool: "reference_remove", tokens: ["tidy-fjord", "KAN-641"], positional: ["workspace", "reference"]))
    }
}
