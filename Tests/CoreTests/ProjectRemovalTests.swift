import Testing
import Foundation
@testable import Core

@Suite("Removing a project")
struct ProjectRemovalTests {
    private func workspace(_ name: String, state: WorkspaceState = .active) -> Workspace {
        var made = Workspace(
            repoID: RepoID("r"), name: name, branch: name, path: "/tmp/\(name)", baseBranch: "main"
        )
        if state != .active { made.archive() }
        return made
    }

    @Test("counts what goes, and says the folders stay")
    func countsTheWorkspaces() {
        let text = ProjectRemoval.consequences(
            workspaces: [workspace("one"), workspace("two")], runningAgents: 0
        )
        #expect(text.contains("its 2 active workspaces and their transcripts"))
        #expect(text.contains("Nothing on disk is deleted"))
        #expect(text.contains("the worktrees stay checked out"))
    }

    @Test("a project with nothing in it promises nothing about worktrees")
    func saysNothingAboutWorktreesThatDoNotExist() {
        let text = ProjectRemoval.consequences(workspaces: [], runningAgents: 0)
        #expect(text == "UplinkDev forgets this project. Nothing on disk is deleted: the repository stays where it is.")
    }

    @Test("archived workspaces are counted as archived")
    func countsArchivedSeparately() {
        let text = ProjectRemoval.consequences(
            workspaces: [workspace("gone", state: .archived)], runningAgents: 0
        )
        #expect(text.contains("its 1 archived workspace."))
        #expect(!text.contains("worktrees stay checked out"))
    }

    @Test("says when an agent is working, because removing the project stops it")
    func warnsAboutOneRunningAgent() {
        let text = ProjectRemoval.consequences(
            workspaces: [workspace("one"), workspace("two")], runningAgents: 1
        )
        #expect(text.contains("An agent is working in one of them right now, and it is stopped."))
    }

    @Test("counts them when there is more than one")
    func warnsAboutSeveralRunningAgents() {
        let text = ProjectRemoval.consequences(
            workspaces: [workspace("one"), workspace("two"), workspace("three")], runningAgents: 3
        )
        #expect(text.contains("Agents are working in 3 of them right now, and they are stopped."))
    }

    @Test("names the canvas edits that would be lost, after what is kept")
    func namesCanvasLosses() {
        let text = ProjectRemoval.consequences(
            workspaces: [workspace("one")], runningAgents: 0,
            canvasLosses: ["the canvas edits in deck.udcanvas, which have not reached the file"]
        )
        #expect(text.hasSuffix("if they are no longer wanted.\n\nThis would lose:\n\u{2022} the canvas edits in deck.udcanvas, which have not reached the file"))
    }

    @Test("says nothing about agents when none are working")
    func saysNothingWhenNothingIsRunning() {
        let text = ProjectRemoval.consequences(workspaces: [workspace("one")], runningAgents: 0)
        #expect(!text.lowercased().contains("agent"))
    }
}
