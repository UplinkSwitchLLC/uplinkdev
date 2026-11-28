import Foundation
import Testing
@testable import Core

@Suite("Where visual checks are kept", .tags(.persistence), .scratchDirectory)
struct VisualCheckShelfTests {
    @Test("a picture goes into the git-ignored scratch folder and the index into the settings key")
    func stored() async throws {
        let world = try await VisualCheckWorld.make("vc-stored")
        let check = try await world.record(VisualPictures.png(), .before)
        let shot = try #require(check.before)
        let path = VisualCheckShelf.path(of: shot.file, worktree: world.workspace.path)
        #expect(path.hasPrefix(world.workspace.path + "/.uplinkdev/scratch/visual/"))
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(shot.size == VisualCheckPixelSize(width: 40, height: 30))
        #expect(try await world.store.setting("visual.\(world.workspace.id)")?.contains(shot.file) == true)
        #expect(try await Git.hasUncommittedChanges(worktree: world.workspace.path) == false)

        let loaded = await world.shelf.checks(in: world.workspace, store: world.store)
        #expect(loaded == [check])
    }

    @Test("each shot records the commit and whether the worktree had uncommitted changes")
    func gitState() async throws {
        let world = try await VisualCheckWorld.make("vc-git")
        let head = try await Git.headSHA(of: world.repo.path)
        let clean = await VisualCheckGitState.read(worktree: world.repo.path)
        #expect(clean == VisualCheckGitState(commit: head, isDirty: false))

        try world.repo.write("README.md", "changed\n")
        let dirty = await VisualCheckGitState.read(worktree: world.repo.path)
        #expect(dirty == VisualCheckGitState(commit: head, isDirty: true))

        let check = try await world.shelf.record(
            VisualPictures.png(), phase: .after, name: "page", subject: .route(url: "http://localhost:3000/", viewport: nil),
            in: world.workspace, git: dirty, store: world.store
        )
        #expect(check.after?.commit == head)
        #expect(check.after?.isDirty == true)
        #expect(check.after?.stateLabel == "commit \(head.prefix(8)) with uncommitted changes")
    }

    @Test("capturing a phase again replaces its picture and removes the old file")
    func replaces() async throws {
        let world = try await VisualCheckWorld.make("vc-replace")
        let first = try await world.record(VisualPictures.png(), .before)
        let second = try await world.record(VisualPictures.png(block: (x: 1, y: 1, size: 2)), .before)
        #expect(first.id == second.id)
        let old = try #require(first.before)
        #expect(!FileManager.default.fileExists(atPath: VisualCheckShelf.path(of: old.file, worktree: world.workspace.path)))
        #expect(await world.shelf.checks(in: world.workspace, store: world.store).count == 1)
    }

    @Test("past the count, the oldest check goes first, files and all")
    func prunesByCount() async throws {
        let world = try await VisualCheckWorld.make("vc-count", limits: VisualCheckLimits(checks: 2, bytes: .max))
        let oldest = try await world.record(VisualPictures.png(), .before, name: "one")
        _ = try await world.record(VisualPictures.png(), .before, name: "two")
        _ = try await world.record(VisualPictures.png(), .before, name: "three")
        let names = await world.shelf.checks(in: world.workspace, store: world.store).map(\.name)
        #expect(names == ["two", "three"])
        let file = try #require(oldest.before?.file)
        #expect(!FileManager.default.fileExists(atPath: VisualCheckShelf.path(of: file, worktree: world.workspace.path)))
    }

    @Test("past the bytes, the oldest go first and the one just taken is always kept")
    func prunesByBytes() throws {
        let start = Date(timeIntervalSince1970: 0)
        func check(_ name: String, bytes: Int, at seconds: Double) -> VisualCheck {
            VisualCheck(
                workspace: WorkspaceID("w"), name: name, subject: .window(bundle: nil, titleMatch: "x"),
                before: VisualCheckShot(
                    file: name, size: VisualCheckPixelSize(width: 1, height: 1), bytes: bytes,
                    takenAt: start.addingTimeInterval(seconds), commit: nil, isDirty: false
                ),
                createdAt: start
            )
        }
        let all = [check("a", bytes: 40, at: 1), check("b", bytes: 40, at: 2), check("c", bytes: 40, at: 3)]
        let limits = VisualCheckLimits(checks: 10, bytes: 90)
        let pruned = limits.prune(all, keeping: all[2].id)
        #expect(pruned.kept.map(\.name) == ["b", "c"])
        #expect(pruned.removed.map(\.name) == ["a"])

        let huge = check("huge", bytes: 500, at: 0)
        let alone = limits.prune([huge], keeping: huge.id)
        #expect(alone.kept.map(\.name) == ["huge"])
        let oldestKept = limits.prune(all + [huge], keeping: huge.id)
        #expect(oldestKept.kept.map(\.name) == ["huge"])
    }

    @Test("a picture whose file is gone reads as missing, and delete takes the files with it")
    func missingAndDelete() async throws {
        let world = try await VisualCheckWorld.make("vc-delete")
        _ = try await world.record(VisualPictures.png(), .before)
        let check = try await world.record(VisualPictures.png(), .after)
        let after = try #require(check.after)
        try FileManager.default.removeItem(atPath: VisualCheckShelf.path(of: after.file, worktree: world.workspace.path))
        let loaded = try #require(await world.shelf.checks(in: world.workspace, store: world.store).first)
        #expect(loaded.after == nil)
        #expect(await world.shelf.compare(loaded, worktree: world.workspace.path).verdict == .missing([.after]))

        try await world.shelf.delete(check.id, in: world.workspace, store: world.store)
        #expect(await world.shelf.checks(in: world.workspace, store: world.store).isEmpty)
        #expect(try await world.store.setting("visual.\(world.workspace.id)") == nil)
        let before = try #require(check.before)
        #expect(!FileManager.default.fileExists(atPath: VisualCheckShelf.path(of: before.file, worktree: world.workspace.path)))
    }

    @Test("a check is only ever listed in its own workspace")
    func ownWorkspace() async throws {
        let world = try await VisualCheckWorld.make("vc-own")
        _ = try await world.record(VisualPictures.png(), .before)
        #expect(await world.shelf.checks(in: world.neighbour, store: world.store).isEmpty)
    }

    @Test("the Visual tab is offered only when the workspace has a check, right after Changes")
    func tabAvailability() {
        #expect(!InspectorTab.available(for: nil).contains(.visual))
        #expect(InspectorTab.available(for: nil, hasVisualChecks: true) == [.allFiles, .changes, .visual])
        #expect(InspectorTab.resolve(.visual, available: InspectorTab.available(for: nil)) == .changes)
    }

    @Test("the viewer offers the slider only when the two can be compared")
    func viewing() {
        let shot = VisualCheckShot(
            file: "f", size: VisualCheckPixelSize(width: 1, height: 1), bytes: 1, takenAt: Date(), commit: nil, isDirty: false
        )
        let onlyBefore = VisualCheck(workspace: WorkspaceID("w"), name: "n", subject: .window(bundle: nil, titleMatch: "t"), before: shot, createdAt: Date())
        #expect(VisualCheckViewing.available(for: onlyBefore, comparison: nil) == [.before])
        #expect(VisualCheckViewing.opening(.slider, among: [.before]) == .before)
        var both = onlyBefore
        both.after = shot
        let compared = VisualCheckComparison(verdict: .unchanged, diffPath: "/d.png")
        #expect(VisualCheckViewing.available(for: both, comparison: compared) == [.before, .after, .diff, .slider])
        let sized = VisualCheckComparison(verdict: .sizeChanged(before: shot.size, after: shot.size))
        #expect(VisualCheckViewing.available(for: both, comparison: sized) == [.before, .after])
    }
}
