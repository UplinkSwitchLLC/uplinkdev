import Foundation
import Testing
@testable import Core

@Suite("project_hide and project_unhide", .tags(.persistence), .scratchDirectory)
struct ProjectHideToolTests {
    private func request(_ tool: String, _ project: String?) -> MCPRequest {
        MCPRequest(
            id: .number(1),
            method: tool,
            params: project.map { .object(["project": .string($0)]) } ?? .object([:])
        )
    }

    private func seed(_ store: Store) async throws -> (Repo, Repo) {
        let ember = try await store.upsert(Repo(name: "ember", path: "/tmp/ember", sortOrder: 0))
        let uplinkdev = try await store.upsert(Repo(name: "uplinkdev", path: "/tmp/uplinkdev", sortOrder: 1))
        return (ember, uplinkdev)
    }

    @Test("only the owner sees either of them")
    func roleGate() {
        let toolbox = BridgeToolbox(handlers: [ProjectHideTool(), ProjectUnhideTool()])

        #expect(toolbox.tools(for: .workspace).isEmpty)
        #expect(toolbox.tools(for: .owner).map(\.name) == ["project_hide", "project_unhide"])
        #expect(BridgeToolbox.standard.tools(for: .owner).map(\.name)
            .contains(["project_hide", "project_unhide"].first!))
    }

    @Test("neither is answered by UplinkDev on the owner's behalf")
    func notSelfApproved() {
        #expect(!BridgeToolApproval.isSelfApproved(
            toolName: BridgeToolApproval.toolPrefix + "project_hide"
        ))
        #expect(!BridgeToolApproval.isSelfApproved(
            toolName: BridgeToolApproval.toolPrefix + "project_unhide"
        ))
    }

    @Test("hiding a project stores it, and says what is left showing")
    func hides() async throws {
        let store = try makeTestStore("hide")
        let (ember, _) = try await seed(store)

        let result = await ProjectHideTool()
            .call(request("project_hide", "ember"), as: .owner, store: store)

        #expect(!result.isError)
        #expect(result.text.contains("\"state\" : \"hidden\""))
        #expect(result.text.contains("1 project is still showing"))
        #expect(try await store.repo(id: ember.id)?.hidden == true)
    }

    @Test("hiding a hidden project changes nothing and is not an error")
    func hidingTwice() async throws {
        let store = try makeTestStore("hide-twice")
        _ = try await seed(store)
        let tool = ProjectHideTool()

        _ = await tool.call(request("project_hide", "ember"), as: .owner, store: store)
        let again = await tool.call(request("project_hide", "ember"), as: .owner, store: store)

        #expect(!again.isError)
        #expect(again.text.contains("\"state\" : \"already_hidden\""))
        #expect(again.text.contains("Nothing changed."))
    }

    @Test("unhiding puts it back, and is not an error for a project that was showing")
    func unhides() async throws {
        let store = try makeTestStore("unhide")
        let (ember, _) = try await seed(store)
        _ = await ProjectHideTool()
            .call(request("project_hide", "/tmp/ember"), as: .owner, store: store)

        let back = await ProjectUnhideTool()
            .call(request("project_unhide", "ember"), as: .owner, store: store)

        #expect(!back.isError)
        #expect(back.text.contains("\"state\" : \"showing\""))
        #expect(try await store.repo(id: ember.id)?.hidden == false)

        let again = await ProjectUnhideTool()
            .call(request("project_unhide", "ember"), as: .owner, store: store)
        #expect(!again.isError)
        #expect(again.text.contains("\"state\" : \"already_showing\""))
    }

    @Test("hiding the last showing project says how to get one back")
    func hidingEverything() async throws {
        let store = try makeTestStore("hide-all")
        _ = try await seed(store)
        let tool = ProjectHideTool()

        _ = await tool.call(request("project_hide", "ember"), as: .owner, store: store)
        let last = await tool.call(request("project_hide", "uplinkdev"), as: .owner, store: store)

        #expect(!last.isError)
        #expect(last.text.contains("No projects are left showing"))
        #expect(last.text.contains("project_unhide"))
    }

    @Test("a call with no project named says how to find one")
    func needsAProject() async throws {
        let store = try makeTestStore("hide-noargs")
        _ = try await seed(store)

        let result = await ProjectHideTool()
            .call(request("project_hide", nil), as: .owner, store: store)

        #expect(result.isError)
        #expect(result.text.contains("project_hide needs the project"))
        #expect(result.text.contains("project_list"))
    }

    @Test("an unknown name names what UplinkDev does have and says retrying will not help")
    func unknownProject() async throws {
        let store = try makeTestStore("hide-unknown")
        _ = try await seed(store)

        let result = await ProjectHideTool()
            .call(request("project_hide", "flair"), as: .owner, store: store)

        #expect(result.isError)
        #expect(result.text.contains("'ember'"))
        #expect(result.text.contains("Retrying with the same name will fail the same way"))
        #expect(!result.text.contains("workspace"))
    }

    @Test("two projects with one name are refused rather than guessed between")
    func ambiguousProject() async throws {
        let store = try makeTestStore("hide-ambiguous")
        _ = try await store.upsert(Repo(name: "ember", path: "/tmp/one/ember"))
        _ = try await store.upsert(Repo(name: "ember", path: "/tmp/two/ember"))

        let result = await ProjectHideTool()
            .call(request("project_hide", "ember"), as: .owner, store: store)

        #expect(result.isError)
        #expect(result.text.contains("/tmp/one/ember"))
        #expect(result.text.contains("/tmp/two/ember"))
        let stored = try await store.repos()
        #expect(stored.allSatisfy { !$0.hidden })
    }

    @Test("with nothing registered it says so rather than listing nothing")
    func nothingRegistered() async throws {
        let store = try makeTestStore("hide-empty")

        let result = await ProjectUnhideTool()
            .call(request("project_unhide", "ember"), as: .owner, store: store)

        #expect(result.isError)
        #expect(result.text.contains("UplinkDev has no projects"))
        #expect(result.text.contains("project_add"))
    }

    @Test("project_list reports hidden state, and says what hidden means")
    func listingReportsHidden() async throws {
        let store = try makeTestStore("hide-listing")
        _ = try await seed(store)
        _ = await ProjectHideTool()
            .call(request("project_hide", "ember"), as: .owner, store: store)

        let listing = await ProjectListTool().call(
            MCPRequest(id: .number(1), method: "project_list", params: nil),
            as: .owner,
            store: store
        )

        #expect(!listing.isError)
        #expect(listing.text.contains("\"hidden\" : true"))
        #expect(listing.text.contains("\"hidden\" : false"))
        #expect(listing.text.contains("\"hidden_projects\" : 1"))
        #expect(listing.text.contains("project_unhide"))
    }
}
