import Foundation
import Testing
@testable import Core

@Suite("fleet briefing")
struct FleetBriefingTests {
    static let now = Date(timeIntervalSince1970: 1_795_000_000)
    static let since = now.addingTimeInterval(-8 * 3_600)
    static let utc = TimeZone(identifier: "UTC") ?? .current
    static let british = Locale(identifier: "en_GB")
    static let repo = Repo(name: "ember", path: "/tmp/ember", defaultBranch: "main")

    static func night() -> FleetInput {
        var queue = TaskQueue()
        var results: [QueuedTaskID: QueuedTaskResult] = [:]
        var workspaces: [WorkspaceID: Workspace] = [:]
        var forges: [WorkspaceID: FleetForge] = [:]
        func add(_ id: String, _ events: [QueuedTaskEvent], verify: Bool = true, fill: (inout QueuedTaskResult) -> Void) {
            var task = QueuedTask(
                id: QueuedTaskID(id), projectID: repo.id, prompt: "Task \(id)\nmore detail",
                verification: verify ? QueuedVerification(command: "make test") : nil
            )
            let workspace = Workspace(repoID: repo.id, name: "ws-\(id)", branch: "b/\(id)", path: "/tmp/\(id)", baseBranch: "main")
            for event in events { task.apply(event, at: since) }
            var result = QueuedTaskResult(id: task.id)
            result.workspaceID = workspace.id
            result.agent = .codex
            result.model = "gpt-5.5"
            result.startedAt = since
            fill(&result)
            _ = queue.add(task)
            results[task.id] = result
            workspaces[workspace.id] = workspace
            forges[workspace.id] = FleetForge(kind: .gitLab)
        }
        let start = QueuedTaskEvent.started(WorkspaceID("w"))
        add("green", [start, .succeeded]) {
            $0.attempts = [QueueAttempt(number: 1, startedAt: since, exitStatus: 0)]
            $0.diff = QueueDiffStat(files: 3, additions: 40, deletions: 12)
            $0.sessionCost = 1.2
            $0.gatewayCost = 0.4
            $0.finishedAt = now.addingTimeInterval(-3_600)
            $0.review = QueueReviewRecord(rounds: 2, clean: true, sentence: "Clean after 2 rounds.")
        }
        add("red", [start, .failed("Verification failed once, and the last time it exited 2.")]) {
            $0.attempts = [QueueAttempt(number: 1, startedAt: since, exitStatus: 2, outputTail: "boom")]
            $0.diff = QueueDiffStat(files: 1, additions: 5, deletions: 0)
            $0.unpriced = true
            $0.finishedAt = now.addingTimeInterval(-1_800)
        }
        add("old", [start, .succeeded]) { $0.finishedAt = since.addingTimeInterval(-60) }
        add("live", [start], verify: false) { $0.needsOwnerSince = now }
        let turnWorkspace = Workspace(repoID: repo.id, name: "by hand", branch: "b/hand", path: "/tmp/hand", baseBranch: "main", additions: 9, deletions: 1, changedFiles: 2)
        let session = Session(workspaceID: turnWorkspace.id, title: "By hand", model: "opus", agentKind: .claudeCode, costUSD: 0.5)
        return FleetInput(
            queue: queue, results: results, projects: [repo.id: repo.name], workspaces: workspaces,
            turns: [FleetAgentTurn(workspace: turnWorkspace, session: session, endedAt: now.addingTimeInterval(-600), isError: false)],
            forges: forges, gatewaySpend: [turnWorkspace.id: 0.25], since: since, now: now
        )
    }

    @Test("the rows: finished tasks since the last look, live ones, and agents that finished by hand; not older ones")
    func rows() throws {
        let rows = FleetBriefing.rows(Self.night())
        #expect(rows.map(\.workspace) == ["ws-live", "by hand", "ws-red", "ws-green"])
        let green = try #require(rows.first { $0.workspace == "ws-green" })
        #expect(green.project == "ember")
        #expect(green.harness == "Codex (gpt-5.5)")
        #expect(green.outcome == .succeeded)
        #expect(green.test == .passed(command: "make test"))
        #expect(green.diffLine == "3 files, +40 -12")
        #expect(green.costLine == "Session $1.20, gateway $0.40")
        #expect(green.reviewLine == "Clean after 2 rounds.")
        #expect(green.pullRequest == .create("Create Merge Request"))
        #expect(green.pullRequestLine == "No merge request yet")

        let red = try #require(rows.first { $0.workspace == "ws-red" })
        #expect(red.test == .failed(command: "make test", ending: "exit 2", tail: "boom"))
        #expect(red.test.line == "Tests failed: exit 2")
        #expect(red.costLine == "Session unpriced")

        let live = try #require(rows.first { $0.workspace == "ws-live" })
        #expect(live.outcome == .needsOwner)
        #expect(live.outcomeLine == "Needs you")
        #expect(live.test == .notRun)
        #expect(live.pullRequest == .unavailable("The task is still running."))

        let hand = try #require(rows.first { $0.workspace == "by hand" })
        #expect(hand.outcome == .agentFinished)
        #expect(hand.costLine == "Session $0.50, gateway $0.25")
        #expect(hand.diffLine == "2 files, +9 -1")
        #expect(hand.pullRequestLine == "UplinkDev is still reading where this project is hosted.")
    }

    @Test("the totals over what the briefing shows")
    func totals() {
        let input = Self.night()
        let rows = FleetBriefing.rows(input)
        let totals = FleetBriefing.totals(input.queue, results: input.results, rows: rows)
        #expect(totals.headline == "1 green, 1 red, 0 blocked")
        #expect(totals.costLine == "Total cost $2.35")
        #expect(totals.linesLine == "67 lines changed")
        #expect(totals.stillLine == "1 still running.")
    }

    @Test("an existing request is shown with its checks, and the forge decides what can be opened")
    func pullRequests() {
        let workspace = Workspace(repoID: Self.repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main")
        let existing = PullRequest(number: 41, title: "t", url: "u", state: "OPEN", isDraft: true, checks: .passing, checksSummary: "4 passed")
        let forge = FleetForge(kind: .gitHub, pullRequest: existing)
        #expect(FleetBriefing.pullRequestAction(forge: forge, outcome: .succeeded, workspace: workspace, url: nil) == .existing(existing))
        #expect(FleetBriefing.pullRequestLine(forge: forge, outcome: .succeeded, workspace: workspace, result: nil) == "#41 draft, checks 4 passed")
        #expect(FleetBriefing.pullRequestAction(forge: FleetForge(kind: .gitHub), outcome: .succeeded, workspace: workspace, url: nil) == .create("Create Pull Request"))
        guard case .unavailable = FleetBriefing.pullRequestAction(forge: FleetForge(kind: .bitbucket), outcome: .succeeded, workspace: workspace, url: nil) else {
            Issue.record("Bitbucket offered"); return
        }
        guard case .unavailable = FleetBriefing.pullRequestAction(forge: FleetForge(kind: nil), outcome: .succeeded, workspace: workspace, url: nil) else {
            Issue.record("no remote offered"); return
        }
        #expect(FleetBriefing.pullRequestAction(forge: FleetForge(kind: .gitHub), outcome: .succeeded, workspace: nil, url: nil) == .unavailable(FleetBriefing.neverStarted))
    }

    @Test("every sentence at a fixed clock")
    func sentences() {
        let reset = Self.now.addingTimeInterval(1_800)
        let clock = FleetBriefing.clock(reset, now: Self.now, locale: Self.british, timeZone: Self.utc)
        #expect(FleetBriefing.parkedSentence(until: reset, now: Self.now, locale: Self.british, timeZone: Self.utc)
            == "Every Claude account it could move to is at its usage limit, so it waits until \(clock) and the other tasks carry on.")
        #expect(FleetBriefing.sinceLine(nil, now: Self.now) == "Everything the queue has finished")
        #expect(FleetBriefing.sinceLine(Self.since, now: Self.now, locale: Self.british, timeZone: Self.utc)
            == "Since \(FleetBriefing.clock(Self.since, now: Self.now, locale: Self.british, timeZone: Self.utc)), when you last looked")
        #expect(FleetBriefing.haltSentence(.failureBreaker(3)) == "3 tasks in a row failed, so the queue stopped starting new ones. Resume it when you have looked.")
        #expect(FleetBriefing.haltSentence(.spendCeiling(spent: 10.5, limit: 10))
            == "The night's spend is $10.50, at its ceiling of $10.00, so the queue stopped starting new tasks.")
        #expect(FleetBriefing.haltSentence(.gatewayBudget("spent")) == "spent")
        #expect(FleetBriefing.lidSentence(preventsSleep: true, lidHeld: true) == "The Mac stays awake while the queue works, with the lid closed too.")
        #expect(FleetBriefing.lidSentence(preventsSleep: true, lidHeld: false).contains("closing the lid still puts it to sleep"))
        #expect(FleetBriefing.lidSentence(preventsSleep: false, lidHeld: true).contains("may sleep"))
        #expect(FleetBriefing.costLine(session: 0, gateway: 0, unpriced: true) == "Session unpriced")
        #expect(FleetBriefing.diffLine(nil) == "No changes")
        var result = QueuedTaskResult(id: QueuedTaskID("x"))
        result.attempts = [QueueAttempt(number: 2, startedAt: Self.now, exitStatus: 0)]
        result.pullRequestURL = "https://x/1"
        #expect(FleetBriefing.succeededSentence(result) == "Finished and verified on attempt 2 with a draft at https://x/1.")
        #expect(QueueRetryPrompt.exhausted(QueueAttempt(number: 3, startedAt: Self.now, timedOut: true), attempts: 3)
            == "Verification failed 3 times, and the last time it ran past its time limit.")
    }

    @Test("the pull request body: prompt, diff stat, verification, review and the extra section")
    func body() {
        var task = QueuedTask(projectID: Self.repo.id, prompt: "Fix the totals", verification: QueuedVerification(command: "make test"))
        task.apply(.started(WorkspaceID("w")))
        var result = QueuedTaskResult(id: task.id)
        result.diff = QueueDiffStat(files: 2, additions: 10, deletions: 3)
        result.attempts = [QueueAttempt(number: 1, startedAt: Self.now, exitStatus: 0)]
        result.review = QueueReviewRecord(rounds: 1, clean: true, sentence: "Clean after 1 round.")
        let body = FleetBriefing.pullRequestBody(task: task, result: result, extra: "## Visual checks\n\nAll match.")
        #expect(body == """
            ## Task

            Fix the totals

            ## Changes

            2 files, +10 -3.

            ## Verification

            `make test` passed.

            ## Review

            Clean after 1 round.

            ## Visual checks

            All match.

            Opened as a draft by UplinkDev's overnight queue.
            """)
        let bare = FleetBriefing.pullRequestBody(task: QueuedTask(projectID: Self.repo.id, prompt: "x"), result: nil, extra: nil)
        #expect(bare.contains("No verification command was run."))
        #expect(!bare.contains("## Review"))
    }
}
