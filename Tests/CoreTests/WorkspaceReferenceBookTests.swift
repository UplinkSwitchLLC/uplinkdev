import Foundation
import Testing
@testable import Core

@Suite("Workspace reference book", .tags(.persistence), .scratchDirectory)
struct WorkspaceReferenceBookTests {
    private func seed(_ store: Store, branch: String = "feat/KAN-641-cli") async throws -> Workspace {
        let repo = try await store.upsert(Repo(name: "uplinkdev", path: TestScratch.unique("repo")))
        return try await store.upsert(Workspace(
            repoID: repo.id, name: "refs", branch: branch, path: TestScratch.unique("tree"), baseBranch: "main"
        ))
    }

    private func reference(_ text: String) throws -> WorkspaceReference {
        try WorkspaceReferenceParser.parse(text).get()
    }

    @Test("a link round trips through one settings key, and a duplicate or an absent removal is a no-op")
    func roundTrip() async throws {
        let store = try makeTestStore("refs-round")
        let workspace = try await seed(store)
        let link = try reference("https://gitlab.com/uplinkswitch/uplinkdev/-/merge_requests/12")

        let first = try await WorkspaceReferenceBook.add(link, to: workspace.id, by: .owner, in: store)
        guard case .added(let saved) = first else { Issue.record("\(first)"); return }
        #expect(saved.addedBy == .owner)
        #expect(saved.addedAt != nil)

        let again = try await WorkspaceReferenceBook.add(
            try reference("https://GITLAB.com/UplinkSwitch/uplinkdev/-/merge_requests/12?x=1"), to: workspace.id, by: .agent, in: store
        )
        #expect(again == .alreadyThere(saved))
        #expect(await WorkspaceReferenceBook.stored(for: workspace.id, in: store) == [saved])
        #expect(try await store.setting(WorkspaceReferenceBook.key)?.contains(workspace.id.rawValue) == true)

        let listed = await WorkspaceReferenceBook.references(for: workspace, in: store)
        #expect(listed.map(\.label) == ["uplinkswitch/uplinkdev!12", "KAN-641"])

        let removed = try await WorkspaceReferenceBook.remove(link, from: workspace, in: store)
        #expect(removed == .removed(saved))
        let absent = try await WorkspaceReferenceBook.remove(link, from: workspace, in: store)
        #expect(absent == .absent(link))
        let branchKey = try await WorkspaceReferenceBook.remove(try reference("KAN-641"), from: workspace, in: store)
        guard case .fromBranch = branchKey else { Issue.record("\(branchKey)"); return }
        #expect(try await store.setting(WorkspaceReferenceBook.key) == nil)
    }

    @Test("concurrent adds all land, because each is one read and write with no suspension between")
    func concurrentAdds() async throws {
        let store = try makeTestStore("refs-concurrent")
        let workspace = try await seed(store)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 1...30 {
                group.addTask {
                    let link = try WorkspaceReferenceParser.parse("https://github.com/o/r/pull/\(number)").get()
                    _ = try await WorkspaceReferenceBook.add(link, to: workspace.id, by: .agent, in: store)
                }
            }
            try await group.waitForAll()
        }
        let stored = await WorkspaceReferenceBook.stored(for: workspace.id, in: store)
        #expect(Set(stored.compactMap(\.number)) == Set(1...30))
    }

    @Test("a workspace holds at most fifty links")
    func bounded() async throws {
        let store = try makeTestStore("refs-bounded")
        let workspace = try await seed(store)
        for number in 1...WorkspaceReference.maximumPerWorkspace {
            _ = try await WorkspaceReferenceBook.add(
                try reference("https://github.com/o/r/issues/\(number)"), to: workspace.id, by: .owner, in: store
            )
        }
        let over = try await WorkspaceReferenceBook.add(try reference("https://github.com/o/r/issues/999"), to: workspace.id, by: .owner, in: store)
        #expect(over == .full)
    }

    @Test("archiving keeps the links, and a deleted workspace's links are pruned when read")
    func archiveAndDelete() async throws {
        let store = try makeTestStore("refs-prune")
        let kept = try await seed(store)
        let gone = try await seed(store)
        for workspace in [kept, gone] {
            _ = try await WorkspaceReferenceBook.add(try reference("KAN-9"), to: workspace.id, by: .owner, in: store)
        }
        _ = try await store.update(workspaceID: kept.id) { $0.state = .archived }
        try await store.deleteWorkspace(id: gone.id)

        let all = await WorkspaceReferenceBook.all(in: store)
        #expect(Set(all.keys) == [kept.id])
        #expect(try await store.setting(WorkspaceReferenceBook.key)?.contains(gone.id.rawValue) == false)
    }

    @Test("a bare key is saved without a link and takes the current Jira site when read")
    func bareKeyFollowsTheSite() async throws {
        let store = try makeTestStore("refs-bare")
        let workspace = try await seed(store, branch: "main")
        _ = try await WorkspaceReferenceSite.save("old.atlassian.net", to: store)
        let keyed = try WorkspaceReferenceParser.parse("KAN-7", context: WorkspaceReferenceContext(jiraSite: "old.atlassian.net")).get()
        _ = try await WorkspaceReferenceBook.add(keyed, to: workspace.id, by: .owner, in: store)
        #expect(await WorkspaceReferenceBook.stored(for: workspace.id, in: store).first?.url == nil)
        _ = try await WorkspaceReferenceSite.save("new.atlassian.net", to: store)
        #expect(await WorkspaceReferenceBook.references(for: workspace, in: store).first?.url == "https://new.atlassian.net/browse/KAN-7")
        _ = try await WorkspaceReferenceSite.save("", to: store)
        #expect(await WorkspaceReferenceBook.references(for: workspace, in: store).first?.url == nil)
    }

    @Test("the Jira site is saved normalised, blank clears it, and a bad one is refused")
    func siteSetting() async throws {
        let store = try makeTestStore("refs-site")
        #expect(await WorkspaceReferenceSite.load(from: store) == nil)
        #expect(try await WorkspaceReferenceSite.save("https://Team.atlassian.net/", to: store) == "team.atlassian.net")
        #expect(await WorkspaceReferenceSite.load(from: store) == "team.atlassian.net")
        await #expect(throws: WorkspaceReferenceSiteRefusal.self) {
            try await WorkspaceReferenceSite.save("https://me:pw@team.atlassian.net", to: store)
        }
        #expect(try await WorkspaceReferenceSite.save("  ", to: store) == nil)
        #expect(try await store.setting(WorkspaceReferenceSite.jiraSiteKey) == nil)
    }
}
