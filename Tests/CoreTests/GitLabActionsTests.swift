import Foundation
import Testing
@testable import Core

@Suite("Logs, merging, opening and checking out GitLab merge requests")
struct GitLabActionsTests {
    private actor Calls {
        var seen: [[String]] = []
        func record(_ arguments: [String]) { seen.append(arguments) }
    }

    private static func ok(_ text: String) -> ShellResult { ShellResult(status: 0, stdout: text, stderr: "") }

    @Test("a job link names its project, however deep, and its job")
    func jobTarget() throws {
        let target = try #require(GitLabJobTarget.parse(detailsURL: "https://gitlab.com/group/sub/app/-/jobs/18316032272"))
        #expect(target == GitLabJobTarget(host: "gitlab.com", project: "group/sub/app", job: 18316032272))
        #expect(target.belongs(to: ForgeRepository(kind: .gitLab, host: "gitlab.com", owner: "group/sub", name: "app")))
        #expect(!target.belongs(to: ForgeRepository(kind: .gitLab, host: "gitlab.com", owner: "group", name: "app")))
        #expect(GitLabJobTarget.parse(detailsURL: "https://gitlab.com/group/app/-/pipelines/3") == nil)
        #expect(GitLabJobTarget.parse(detailsURL: "https://github.com/group/app/-/jobs/3") == nil)
        #expect(GitLabJobTarget.parse(detailsURL: "http://gitlab.com/group/app/-/jobs/3") == nil)
        #expect(CheckFailureHandoff.logTarget(detailsURL: "https://gitlab.com/group/app/-/jobs/3") == nil)
    }

    @Test("a job's trace loses its timestamps, stream markers and section markers, then is cut as GitHub's is")
    func trace() {
        let lines = CheckFailureHandoff.clean(GitLab.cleanTrace(GitLabFixtures.trace))
        #expect(lines == [
            "Running with gitlab-runner 19.7.0~pre.2722.gd797ffaa (d797ffaa)",
            "Resolving secrets",
            "",
            "Cleaning up project directory and file based variables",
            "",
            "ERROR: Job failed: exit code 1",
        ])

        let long = (1...400).map { "2026-11-24T10:36:16.376525Z 00O line \($0)" }.joined(separator: "\n")
        let excerpt = CheckFailureHandoff.excerpt(GitLab.cleanTrace(long))
        #expect(excerpt.totalLines == 400)
        #expect(excerpt.droppedLines == 400 - CheckFailureHandoff.headLines - CheckFailureHandoff.tailLines)
        #expect(excerpt.text.hasPrefix("line 1\n"))
        #expect(excerpt.text.hasSuffix("line 400"))
    }

    @Test("Ask to fix reads a failed job's log through the jobs trace API, and never another project's")
    func failedLog() async {
        let calls = Calls()
        let run = CheckRun(
            name: "workload", status: "COMPLETED", conclusion: "FAILURE",
            detailsURL: "https://gitlab.com/group/sub/app/-/jobs/18316032272"
        )
        let other = CheckRun(
            name: "x", status: "COMPLETED", conclusion: "FAILURE", detailsURL: "https://gitlab.com/someone/else/-/jobs/1"
        )
        let (log, refused) = await Forge.$remoteOverride.withValue({ _ in "https://gitlab.com/group/sub/app.git" }) {
            await GitLab.$commandOverride.withValue({ arguments, _ in
                await calls.record(arguments)
                return Self.ok(GitLabFixtures.trace)
            }) {
                let worktree = TestScratch.unique("gitlab-log")
                return (
                    await ForgePullRequests.failedLog(of: run, worktree: worktree),
                    await ForgePullRequests.failedLog(of: other, worktree: worktree)
                )
            }
        }
        #expect(log?.contains("ERROR: Job failed: exit code 1") == true)
        #expect(log?.contains("section_start") == false)
        #expect(refused == nil)
        #expect(await calls.seen == [["api", "--hostname", "gitlab.com", "projects/group%2Fsub%2Fapp/jobs/18316032272/trace"]])
    }

    @Test("the merge method becomes glab's flags, and auto-merge is always turned off")
    func mergeFlags() {
        #expect(GitHub.MergeMethod.merge.flag(on: .gitLab) == "--auto-merge=false")
        #expect(GitHub.MergeMethod.squash.flag(on: .gitLab) == "--squash --auto-merge=false")
        #expect(GitHub.MergeMethod.rebase.flag(on: .gitLab) == "--rebase --auto-merge=false")

        let context = MergePromptContext(
            workspaceName: "w", number: 24, title: "", branch: "", baseBranch: "main", method: .squash, forge: .gitLab
        )
        #expect(context.values[PromptRegistry.MergePullRequest.branch]?.hasPrefix("(glab did") == true)
        #expect(context.squashSubjectStep == nil)
    }

    @Test("the merge steps name glab, the jobs, and the CI file a fix must not touch")
    func mergeInstructions() {
        for text in [MergeInstructions.canonical(for: .gitLab), MergeInstructions.appOnly(for: .gitLab)] {
            #expect(text.contains("glab mr merge <number> <method flags> --yes"))
            #expect(text.contains("--auto-merge=false"))
            #expect(text.contains("glab ci trace <job id>"))
            #expect(text.contains(".gitlab-ci.yml"))
            #expect(!text.contains("gh pr merge"))
            #expect(!text.unicodeScalars.contains { $0.value == 0x2014 || $0.value == 0x2013 })
        }
        #expect(MergeInstructions.appOnly(for: .gitLab).contains("Delete no branch on the server"))
    }

    @Test("asking the agent to open one names glab mr create with explicit flags, never --fill or --web")
    func openingInstructions() async {
        let worktree = TestScratch.unique("gitlab-instructions")
        let text = await PullRequestInstructions.turn("Create.", in: worktree, authority: .appOnly, forge: .gitLab)
        #expect(text.contains("glab mr create --source-branch <this branch> --target-branch"))
        #expect(text.contains("Never `--fill`"))
        #expect(!text.contains("gh pr create"))
        #expect(PromptRegistry.defaultTemplate(for: .markReadyForReview, forge: .gitLab).contains("glab mr update <number> --ready"))
        #expect(PromptRegistry.defaultTemplate(for: .createPullRequest, forge: .gitLab).contains("merge request"))
        #expect(PromptRegistry.defaultTemplate(for: .fixConflicts, forge: .gitLab).contains("GitLab will not merge"))
    }

    @Test("creating a merge request passes every field as its own flag, and reads the result back")
    func createArguments() {
        let repository = ForgeRepository(kind: .gitLab, host: "gitlab.com", owner: "group/sub", name: "app")
        #expect(GitLab.createArguments(
            source: "feature", target: "main", title: "feat: x", body: "Body.", draft: true, in: repository
        ) == [
            "mr", "create", "--source-branch", "feature", "--target-branch", "main",
            "--title", "feat: x", "--description", "Body.", "--yes", "--repo", "group/sub/app", "--draft",
        ])
    }

    @Test("ForgePullRequests.create opens a GitLab merge request from the checked out branch")
    func create() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try await Shell.check("git", ["checkout", "-q", "-b", "feature/rate-card"], cwd: repo.path)
        let calls = Calls()
        let pullRequest = try await Forge.$remoteOverride.withValue({ _ in "git@gitlab.com:group/sub/app.git" }) {
            try await GitLab.$commandOverride.withValue({ arguments, _ in
                await calls.record(arguments)
                if arguments.first == "mr" { return Self.ok("https://gitlab.com/group/sub/app/-/merge_requests/750\n") }
                if arguments[3].contains("?") { return Self.ok("[\(GitLabFixtures.mergeRequest())]") }
                return Self.ok(GitLabFixtures.mergeRequest())
            }) {
                try await ForgePullRequests.create(
                    worktree: repo.path, base: "main", title: " design: rate card ", body: "Adds it.", draft: true
                )
            }
        }
        #expect(pullRequest.number == 750)
        #expect(pullRequest.isDraft)
        #expect(pullRequest.forge == .gitLab)
        let seen = await calls.seen
        #expect(seen.first?.prefix(8) == ["mr", "create", "--source-branch", "feature/rate-card", "--target-branch", "main", "--title", "design: rate card"])
        #expect(seen.count == 3)
    }

    @Test("a merge request is not opened against an invalid base, or with no title")
    func createRefusals() async {
        await #expect(throws: GitHubError.self) {
            try await GitLab.createMergeRequest(worktree: "/nowhere", base: "-x", title: "t", body: "", draft: false)
        }
        await #expect(throws: GitHubError.self) {
            try await GitLab.createMergeRequest(worktree: "/nowhere", base: "main", title: "  ", body: "", draft: false)
        }
    }

    @Test("a merge request is checked out from refs/merge-requests into the new worktree, tracking its branch")
    func checkout() async throws {
        let server = try await TempRepo()
        defer { server.cleanUp() }
        try await Shell.check("git", ["checkout", "-q", "-b", "design/rate-card"], cwd: server.path)
        try server.write("card.txt", "rates\n")
        try await server.commit("design: rate card")
        let head = try await Shell.run("git", ["rev-parse", "HEAD"], cwd: server.path).trimmed
        try await Shell.check("git", ["update-ref", "refs/merge-requests/750/head", head], cwd: server.path)
        try await Shell.check("git", ["checkout", "-q", "main"], cwd: server.path)

        let client = TempRepo(existing: TestScratch.unique("gitlab-client"))
        defer { client.cleanUp() }
        try await Shell.check("git", ["clone", "-q", server.path, client.path], cwd: server.path)
        try await Shell.check("git", ["checkout", "-q", "--detach"], cwd: client.path)

        let request = PullRequestListing(number: 750, title: "design: rate card", headRefName: "design/rate-card", baseRefName: "main")
        try await GitLab.checkoutPullRequest(request, into: client.path, localBranch: "review-750")

        #expect(try await Shell.run("git", ["rev-parse", "HEAD"], cwd: client.path).trimmed == head)
        #expect(try await Git.currentBranch(of: client.path) == "review-750")
        #expect(try await Shell.run("git", ["config", "branch.review-750.merge"], cwd: client.path).trimmed
            == "refs/heads/design/rate-card")
        #expect(GitLab.fetchArguments(number: 750, remote: "origin")
            == ["fetch", "origin", "+refs/merge-requests/750/head:refs/remotes/origin/merge-requests/750"])
    }

    @Test("Git Hosting lists GitLab with this Mac's sign-in only, and every profile follows it")
    func hosting() {
        #expect(GitHosting.hosts.last == .gitLab)
        #expect(ProfileForgeChoice.own.source(for: .gitLab) == .inherits)
        #expect(GitHosting.canSignOut(.gitLab, account: .signedIn("owner on gitlab.com")))
        #expect(GitLab.signInArguments() == ["auth", "login", "--hostname", "gitlab.com"])
        #expect(GitLab.signOutArguments(host: "gitlab.com") == ["auth", "logout", "--hostname", "gitlab.com"])
        #expect(GitHostingWording.cli(.gitLab) == "glab")
        #expect(GitHostingWording.install(.gitLab) == "brew install glab")
        #expect(SetupTool.gitLab.isOptional)
        #expect(SetupTool.displayOrder.last == .gitLab)
        #expect(SetupCheck(tool: .gitLab, outcome: .missing).fix?.command == "brew install glab")
    }
}
