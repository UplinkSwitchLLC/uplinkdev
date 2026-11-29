import Foundation
import Testing
@testable import Core

@Suite("Native git tools", .scratchDirectory, .tags(.git, .subprocess))
struct NativeGitToolTests {
    private func toolbox(_ repo: TempRepo) -> NativeToolbox {
        NativeToolbox(scope: NativeWorktreeScope(workspacePath: repo.path), environment: ProcessInfo.processInfo.environment)
    }

    private func run(_ box: NativeToolbox, _ name: String, _ arguments: String = "{}") async -> NativeToolOutcome {
        await box.run(NativeToolCall(callKey: "g", name: name, arguments: arguments))
    }

    @Test("git_status lists staged, unstaged and untracked files with the branch")
    func status() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try repo.write("tracked.txt", "one\n")
        try await repo.commit("add tracked")
        try repo.write("tracked.txt", "two\n")
        try repo.write("staged.txt", "s\n")
        try await Shell.check("git", ["add", "staged.txt"], cwd: repo.path)
        try repo.write("new folder/loose.txt", "u\n")
        let outcome = await run(toolbox(repo), "git_status")
        #expect(outcome.isError == false)
        #expect(outcome.text == """
            Branch: main (no upstream)
            Staged (1):
              A staged.txt
            Unstaged (1):
              M tracked.txt
            Untracked (1):
              new folder/loose.txt
            """)
    }

    @Test("the porcelain parser reads upstream counts, renames and conflicts")
    func porcelain() {
        let status = NativeGitStatus.parse([
            "# branch.oid abc",
            "# branch.head feat/x",
            "# branch.upstream origin/feat/x",
            "# branch.ab +2 -1",
            "2 R. N... 100644 100644 100644 aaa bbb R100 new name.txt\told.txt",
            "u UU N... 100644 100644 100644 100644 a b c both.txt",
        ])
        #expect(status.branch == "feat/x")
        #expect(status.ahead == 2 && status.behind == 1)
        #expect(status.staged == [NativeGitStatus.Entry("R", "old.txt -> new name.txt")])
        #expect(status.conflicted == ["both.txt"])
        #expect(status.rendered.hasPrefix("Branch: feat/x (tracking origin/feat/x, 2 ahead, 1 behind)\nConflicted (1):"))
    }

    @Test("git_diff shows unstaged or staged changes, by path, and git_log lists commits")
    func diffAndLog() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        try await repo.commit("first")
        try repo.write("a.txt", "a changed\n")
        try repo.write("b.txt", "b changed\n")
        let box = toolbox(repo)
        let both = await run(box, "git_diff")
        #expect(both.text.contains("+a changed") && both.text.contains("+b changed"))
        let one = await run(box, "git_diff", #"{"paths":["a.txt"]}"#)
        #expect(one.text.contains("+a changed") && !one.text.contains("b changed"))
        let staged = await run(box, "git_diff", #"{"staged":true}"#)
        #expect(staged.text.hasPrefix("No staged changes."))
        let outside = await run(box, "git_diff", #"{"paths":["../elsewhere"]}"#)
        #expect(outside.isError)
        let log = await run(box, "git_log", #"{"count":1}"#)
        #expect(log.text.split(separator: "\n").count == 1)
        #expect(log.text.hasSuffix(": first"))
        #expect(try NativeGitTools.logArguments(.object(["count": .integer(5_000)]), in: box.scope).contains("100"))
    }

    @Test("git_diff is cut at its limit with a note")
    func diffLimit() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try repo.write("big.txt", "x\n")
        try await repo.commit("big")
        try repo.write("big.txt", (0 ..< 20_000).map { "line \($0)" }.joined(separator: "\n"))
        let outcome = await run(toolbox(repo), "git_diff")
        #expect(outcome.text.contains("[Diff cut at \(NativeGitTools.diffCharacterLimit) characters of"))
    }

    @Test("git_commit stages and commits, and never pushes")
    func commit() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        let box = toolbox(repo)
        let some = await run(box, "git_commit", #"{"message":"feat: add a","paths":["a.txt"]}"#)
        #expect(some.isError == false)
        #expect(some.text.hasPrefix("Committed. Nothing was pushed."))
        let left = try await Shell.check("git", ["status", "--porcelain"], cwd: repo.path)
        #expect(left.stdout.contains("?? b.txt"))
        let every = await run(box, "git_commit", #"{"message":"feat: add b"}"#)
        #expect(every.isError == false)
        let subjects = try await Shell.check("git", ["log", "--format=%s", "-2"], cwd: repo.path)
        #expect(subjects.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "feat: add b\nfeat: add a")
    }

    @Test("git_commit refuses an empty message, nothing staged, and a path outside")
    func commitRefusals() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        let box = toolbox(repo)
        let before = try await Shell.check("git", ["rev-parse", "HEAD"], cwd: repo.path).stdout
        #expect(await run(box, "git_commit", #"{"message":"   "}"#).text.hasPrefix("The commit message is empty"))
        #expect(await run(box, "git_commit", "{}").isError)
        #expect(await run(box, "git_commit", #"{"message":"nothing"}"#).text.hasPrefix("Nothing is staged"))
        #expect(await run(box, "git_commit", #"{"message":"x","paths":["/etc/hosts"]}"#).isError)
        let after = try await Shell.check("git", ["rev-parse", "HEAD"], cwd: repo.path).stdout
        #expect(before == after)
    }

    @Test("a commit that would run a hook asks even where edits run unasked")
    func hooksAsk() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        let box = toolbox(repo)
        #expect(await box.verdict(for: .gitCommit, mode: .acceptEdits) == .run)
        let hooks = try await Shell.check("git", ["rev-parse", "--path-format=absolute", "--git-path", "hooks"], cwd: repo.path)
            .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(toFile: hooks + "/pre-commit", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hooks + "/pre-commit")
        #expect(await box.verdict(for: .gitCommit, mode: .acceptEdits) == .ask)
        #expect(await box.verdict(for: .gitCommit, mode: .bypassPermissions) == .run)
        #expect(await box.verdict(for: .gitStatus, mode: .plan) == .run)
    }
}
