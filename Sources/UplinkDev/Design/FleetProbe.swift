import AppKit
import Core
import SwiftUI

#if DEBUG
@MainActor
enum FleetProbe {
    private static let flag = "--fleet-probe"
    private static let size = CGSize(width: 900, height: 1_100)

    static var isRequested: Bool { CommandLine.arguments.contains(flag) }

    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { await run() }
        RunLoop.main.run()
        exit(1)
    }

    private static var directory: String {
        ProbeHarness.text(flag, or: NSTemporaryDirectory() + "uplinkdev-fleet")
    }

    private static func run() async {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("\(directory): \(error)\n".utf8))
            exit(1)
        }
        let night = FleetNight.make()
        let rows = FleetBriefing.rows(night.input)
        let totals = FleetBriefing.totals(night.input.queue, results: night.input.results, rows: rows)
        let snapshot = QueueSnapshot(queue: night.input.queue, results: night.input.results, halt: nil, isWorking: true)
        let scenes: [(String, AnyView)] = [
            ("briefing", AnyView(FleetBriefingList(
                rows: rows, totals: totals,
                sinceLine: FleetBriefing.sinceLine(night.since, now: night.input.now), actions: FleetActions()
            ))),
            ("queue", AnyView(FleetQueueList(
                snapshot: snapshot, projects: night.projects, presets: night.presets, lidSentence: FleetBriefing.lidSentence(
                    preventsSleep: true, lidHeld: false
                ), actions: FleetActions()
            ))),
            ("editor", AnyView(FleetTaskEditor(
                projects: night.projects, presets: night.presets, tasks: night.input.queue.tasks, actions: FleetActions(),
                onClose: {}, draft: night.draft
            ))),
        ]
        var written = 0
        for (name, view) in scenes {
            for scheme in [ColorScheme.light, .dark] where await shoot(name, view, scheme: scheme) {
                written += 1
            }
        }
        FileHandle.standardError.write(Data("wrote \(written) of \(scenes.count * 2)\n".utf8))
        exit(written == scenes.count * 2 ? 0 : 1)
    }

    private static func shoot(_ name: String, _ view: AnyView, scheme: ColorScheme) async -> Bool {
        guard let drawn = await OffscreenSnapshot.png(
            of: view.frame(width: size.width, height: size.height), size: size, scheme: scheme, background: Palette.windowBackground
        ) else { return false }
        return (try? drawn.write(to: URL(filePath: directory + "/\(name)-\(scheme).png"))) != nil
    }
}

@MainActor
enum FleetNight {
    struct Night {
        var input: FleetInput
        var projects: [Repo]
        var since: Date
        var draft: FleetTaskDraft
        var presets: [ModelPreset]
    }

    static func make() -> Night {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let since = now.addingTimeInterval(-9 * 3600)
        let ember = Repo(name: "ember", path: "/tmp/ember", defaultBranch: "main")
        let ledger = Repo(name: "ledger", path: "/tmp/ledger", defaultBranch: "main")
        var queue = TaskQueue()
        var results: [QueuedTaskID: QueuedTaskResult] = [:]
        var workspaces: [WorkspaceID: Workspace] = [:]
        var forges: [WorkspaceID: FleetForge] = [:]

        func add(
            _ prompt: String, in repo: Repo, verify: String? = "make test", review: Bool = false, pr: Bool = false,
            events: [QueuedTaskEvent], fill: (inout QueuedTaskResult, WorkspaceID) -> Void
        ) {
            var task = QueuedTask(
                projectID: repo.id, prompt: prompt, launch: QueuedLaunch(preset: "Opus high"),
                verification: verify.map { QueuedVerification(command: $0) }, maxRetries: 2,
                review: review ? QueuedReview(reviewer: ReviewerRequest(preset: "Codex review")) : nil, openPullRequest: pr,
                createdAt: since
            )
            let workspace = Workspace(
                repoID: repo.id, name: QueuedTask.title(of: prompt), branch: "queue/\(task.id.rawValue.prefix(6))",
                path: "/tmp/\(task.id.rawValue)", baseBranch: "main"
            )
            for event in events {
                if case .started = event {
                    task.apply(.started(workspace.id), at: since)
                } else {
                    task.apply(event, at: since)
                }
            }
            forges[workspace.id] = FleetForge(kind: .gitLab)
            var result = QueuedTaskResult(id: task.id)
            result.workspaceID = workspace.id
            result.workspaceName = workspace.name
            result.agent = .claudeCode
            result.model = "opus"
            result.startedAt = since.addingTimeInterval(600)
            fill(&result, workspace.id)
            _ = queue.add(task)
            results[task.id] = result
            workspaces[workspace.id] = workspace
        }

        let started = QueuedTaskEvent.started(WorkspaceID("placeholder"))
        add("Fix the rounding in invoice totals", in: ember, review: true, pr: true, events: [started, .turnEnded(attempt: 1), .succeeded]) { result, id in
            result.attempts = [QueueAttempt(number: 1, startedAt: since, exitStatus: 0)]
            result.review = QueueReviewRecord(rounds: 2, clean: true, sentence: "Clean after 2 rounds.")
            result.diff = QueueDiffStat(files: 4, additions: 120, deletions: 31)
            result.sessionCost = 2.41
            result.gatewayCost = 0.38
            result.finishedAt = now.addingTimeInterval(-5 * 3600)
            result.pullRequestURL = "https://gitlab.com/uplinkswitch/ember/-/merge_requests/41"
            forges[id] = FleetForge(kind: .gitLab, pullRequest: PullRequest(
                number: 41, title: "Fix the rounding", url: "https://gitlab.com/uplinkswitch/ember/-/merge_requests/41",
                state: "OPEN", isDraft: true, checks: .passing, checksSummary: "4 passed"
            ))
        }
        add("Add a CSV export to the ledger screen", in: ledger, events: [started, .turnEnded(attempt: 1), .succeeded]) { result, _ in
            result.attempts = [QueueAttempt(number: 1, startedAt: since, exitStatus: 0)]
            result.diff = QueueDiffStat(files: 2, additions: 64, deletions: 3)
            result.sessionCost = 0.92
            result.finishedAt = now.addingTimeInterval(-4 * 3600)
        }
        add("Migrate the settings reader to the new schema", in: ember, events: [started, .turnEnded(attempt: 3), .failed("Verification failed 3 times, and the last time it exited 2.")]) { result, _ in
            result.attempts = (1...3).map {
                QueueAttempt(number: $0, startedAt: since, exitStatus: 2, outputTail: "Test Suite 'SettingsTests' failed\nXCTAssertEqual failed: (\"v2\") is not equal to (\"v3\")\n** TEST FAILED **")
            }
            result.diff = QueueDiffStat(files: 7, additions: 210, deletions: 98)
            result.sessionCost = 3.10
            result.finishedAt = now.addingTimeInterval(-3 * 3600)
        }
        add("Wire the settings migration into launch", in: ember, events: [.blocked("It depends on 'Migrate the settings reader to the new schema', which failed.")]) { result, _ in
            result.workspaceID = nil
            result.startedAt = nil
            result.finishedAt = now.addingTimeInterval(-3 * 3600)
        }
        add("Speed up the ledger import", in: ledger, events: [started]) { result, _ in
            result.sessionCost = 0.40
            result.unpriced = false
        }
        add("Rename the payout fields", in: ledger, verify: nil, events: [started]) { result, _ in
            result.needsOwnerSince = now.addingTimeInterval(-1_200)
            result.sessionCost = 0
            result.unpriced = true
        }
        var draft = FleetTaskDraft(projectID: ember.id)
        draft.prompt = "Make the invoice PDF use the project's fonts."
        draft.verifyCommand = "make test"
        draft.retries = 2
        draft.reviews = true
        draft.reviewerPreset = "Codex review"
        let input = FleetInput(
            queue: queue, results: results, projects: [ember.id: ember.name, ledger.id: ledger.name],
            workspaces: workspaces, forges: forges, since: since, now: now
        )
        let presets = [
            ModelPreset(name: "Opus high", model: "opus", effort: "high", backend: .claudeCode, permissionMode: .acceptEdits),
            ModelPreset(name: "Codex review", model: "gpt-5.5", effort: "high", backend: .codex, permissionMode: .plan),
        ]
        return Night(input: input, projects: [ember, ledger], since: since, draft: draft, presets: presets)
    }
}
#endif
