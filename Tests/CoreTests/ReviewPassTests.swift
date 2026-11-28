import Foundation
import Testing
@testable import Core

@Suite("review pass", .tags(.persistence, .git), .scratchDirectory)
struct ReviewPassTests {
    final class Harness: @unchecked Sendable {
        let store: Store
        var orders: [AgentWorkspaceOrder] = []
        var origins: [WorkspaceOrigin] = []
        var woken: [SessionID] = []
        var archived: [WorkspaceID] = []
        var startFailure: String?
        var reviewer: Session?

        init(store: Store) { self.store = store }

        struct Refused: LocalizedError {
            let errorDescription: String?
        }

        func seam() -> ReviewPassSeam {
            ReviewPassSeam(
                start: { [self] order, project, _, origin in
                    orders.append(order)
                    origins.append(origin)
                    if let startFailure { throw Refused(errorDescription: startFailure) }
                    let workspace = try await store.upsert(Workspace(
                        repoID: project.id, name: order.name ?? "review", branch: "review/\(orders.count)",
                        path: TestScratch.unique("reviewer"), baseBranch: order.source.baseBranch ?? "main",
                        origin: origin
                    ))
                    let chat = try await store.upsert(Session(
                        workspaceID: workspace.id, title: "Review", model: order.model ?? "opus",
                        agentKind: order.agent ?? .claudeCode, permissionMode: order.permissionMode ?? .auto
                    ))
                    try await store.appendNext(sessionID: chat.id, kind: .user, payload: OrchestrationRows.owner(order.prompt))
                    reviewer = chat
                    return StartedWorkspaceSummary(
                        workspaceID: workspace.id, name: workspace.name, branch: workspace.branch, path: workspace.path
                    )
                },
                wake: { [self] chat in woken.append(chat) },
                archive: { [self] id in
                    archived.append(id)
                    try? await store.update(workspaceID: id) { $0.state = .archived }
                    return nil
                }
            )
        }
    }

    private static func findings(_ line: Int = 6, severity: String = "major") -> String {
        """
        The sixth line is wrong.

        ```json
        {"verdict": "findings", "findings": [
          {"file": "kept.txt", "line": \(line), "severity": "\(severity)", "title": "Shouting", "body": "Lower case it."}
        ]}
        ```
        """
    }

    private static let clean = "All fixed.\n\n```json\n{\"verdict\": \"clean\", \"findings\": []}\n```"

    private func setUp(_ label: String) async throws -> (OrchestrationFixture, Harness, ReviewPass) {
        let path = try await ScratchGit.repository(label)
        let fixture = try await OrchestrationFixture.make(label, workerPath: path)
        let harness = Harness(store: fixture.store)
        return (fixture, harness, ReviewPass(store: fixture.store, seam: harness.seam()))
    }

    private func order(_ fixture: OrchestrationFixture, rounds: Int? = nil) -> ReviewOrder {
        ReviewOrder(worker: fixture.worker, reviewer: ReviewerRequest(agent: .codex, model: "gpt-5.5"), rounds: rounds)
    }

    @Test("findings in round one go to the worker, clean in round two, the lead is told and the reviewer archived")
    func endToEnd() async throws {
        let (fixture, harness, pass) = try await setUp("pass")
        let store = fixture.store
        let started = try await pass.begin(order(fixture), as: fixture.leadIdentity).get()

        #expect(started.loop.state == .waitingForReviewer)
        let reviewerOrder = try #require(harness.orders.first)
        #expect(reviewerOrder.permissionMode == .plan)
        #expect(reviewerOrder.agent == .codex && reviewerOrder.model == "gpt-5.5")
        #expect(reviewerOrder.source == .newBranch(from: "feature/x"))
        #expect(harness.origins.first?.parentWorkspaceID == fixture.lead.id)
        let diff = try #require(await HandoffWorktree.readVerbatim(path: fixture.worker.path, base: "main"))
        #expect(reviewerOrder.prompt == ReviewerPrompt.first(started.brief, diff: diff.text, round: 1, of: 3))
        #expect(started.brief.task == "Fix the totals")
        let reviewer = try #require(harness.reviewer)

        try await OrchestrationRows.turn(store, in: reviewer.id, replying: Self.findings())
        await pass.advance()
        var record = try #require(await pass.record(started.id))
        #expect(record.loop.state == .waitingForWorker(round: 1))
        let kicked = try #require(try await store.pendingDeliveries(sessionID: fixture.workerChat.id).first)
        #expect(kicked.kind == .owner)
        #expect(kicked.body == ReviewKickback.text(
            record.loop.findings, reviewer: "Codex (gpt-5.5)", round: 1, of: 3, workspaceID: fixture.worker.id,
            worktree: fixture.worker.path, index: ReviewDiffIndex(record: diff), template: ReviewPass.defaultTemplate,
            at: Date(timeIntervalSince1970: 0)
        ))
        #expect(harness.woken.contains(fixture.workerChat.id))

        await pass.advance()
        #expect(try #require(await pass.record(started.id)).loop.state == .waitingForWorker(round: 1))

        try await OrchestrationRows.turn(store, in: fixture.workerChat.id, replying: "Fixed it.")
        await pass.advance()
        record = try #require(await pass.record(started.id))
        #expect(record.loop.state == .waitingForReviewer)
        #expect(record.loop.round == 2)
        let again = try #require(try await store.pendingDeliveries(sessionID: reviewer.id).first)
        #expect(again.body.hasPrefix("The worker has answered your findings. This is review round 2 of at most 3."))
        #expect(harness.orders.count == 1)

        try await OrchestrationRows.turn(store, in: reviewer.id, replying: Self.clean)
        await pass.advance()
        record = try #require(await pass.record(started.id))
        #expect(record.loop.state == .clean(rounds: 2))
        #expect(record.reviewerArchived)
        #expect(harness.archived == [reviewer.workspaceID].compactMap(\.self))
        let report = try #require(try await store.pendingDeliveries(sessionID: fixture.leadChat.id).first)
        #expect(report.kind == .report)
        #expect(report.crewMessage?.event == .reviewDone)
        #expect(report.crewMessage?.text == "The review of Invoice totals is clean after 2 rounds")
        #expect(harness.woken.contains(fixture.leadChat.id))
    }

    @Test("findings at the cap stop the loop and the lead is told what is still open")
    func cap() async throws {
        let (fixture, harness, pass) = try await setUp("pass-cap")
        let started = try await pass.begin(order(fixture, rounds: 1), as: fixture.leadIdentity).get()
        try await OrchestrationRows.turn(fixture.store, in: try #require(harness.reviewer).id, replying: Self.findings())
        await pass.advance()
        let record = try #require(await pass.record(started.id))
        #expect(record.loop.state == .stopped(.roundLimit))
        #expect(try await fixture.store.pendingDeliveries(sessionID: fixture.workerChat.id).isEmpty)
        let report = try #require(try await fixture.store.pendingDeliveries(sessionID: fixture.leadChat.id).first)
        #expect(report.crewMessage?.sent.contains("These findings are still open.") == true)
        #expect(report.crewMessage?.sent.contains("Shouting") == true)
        #expect(record.reviewerArchived)
    }

    @Test("a reviewer that cannot start stops the loop with the reason")
    func reviewerFails() async throws {
        let (fixture, harness, pass) = try await setUp("pass-fail")
        harness.startFailure = "eight workspaces already"
        let record = try await pass.begin(order(fixture), as: fixture.leadIdentity).get()
        guard case .stopped(.reviewerFailed(let reason)) = record.loop.state else {
            Issue.record("the loop did not stop: \(record.loop.state)")
            return
        }
        #expect(!reason.isEmpty)
        #expect(try await fixture.store.pendingDeliveries(sessionID: fixture.leadChat.id).count == 1)
    }

    @Test("a reviewer whose turn fails stops the loop")
    func reviewerTurnFails() async throws {
        let (fixture, harness, pass) = try await setUp("pass-turn-fail")
        let started = try await pass.begin(order(fixture), as: fixture.leadIdentity).get()
        let reviewer = try #require(harness.reviewer)
        try await fixture.store.appendNext(
            sessionID: reviewer.id, kind: .result,
            payload: OrchestrationRows.result(subtype: "error_during_execution", isError: true, summary: "API overloaded")
        )
        await pass.advance()
        let record = try #require(await pass.record(started.id))
        #expect(record.loop.state == .stopped(.reviewerFailed("API overloaded")))
    }

    @Test("an unreadable reply is asked again once, in the same chat")
    func unreadableAskedAgain() async throws {
        let (fixture, harness, pass) = try await setUp("pass-unreadable")
        let started = try await pass.begin(order(fixture), as: fixture.leadIdentity).get()
        let reviewer = try #require(harness.reviewer)
        try await OrchestrationRows.turn(fixture.store, in: reviewer.id, replying: "Looks fine to me.")
        await pass.advance()
        let record = try #require(await pass.record(started.id))
        #expect(record.loop.state == .waitingForReviewer && record.loop.retries == 1)
        let correction = try #require(try await fixture.store.pendingDeliveries(sessionID: reviewer.id).first)
        #expect(correction.body.hasPrefix("UplinkDev could not read your review: The reply has no fenced JSON block"))
    }

    @Test("stop ends the loop, tells the lead and archives the reviewer")
    func stop() async throws {
        let (fixture, harness, pass) = try await setUp("pass-stop")
        let started = try await pass.begin(order(fixture), as: fixture.leadIdentity).get()
        let stopped = try #require(await pass.stop(started.id))
        #expect(stopped.loop.state == .stopped(.cancelled))
        #expect(stopped.reviewerArchived)
        #expect(harness.archived.count == 1)
        #expect(try await fixture.store.pendingDeliveries(sessionID: fixture.leadChat.id).first?.crewMessage?.text
            == "The review of Invoice totals stopped: it was stopped")
    }

    @Test("a restart mid-loop picks up where it was, from the store")
    func restart() async throws {
        let (fixture, harness, first) = try await setUp("pass-restart")
        let started = try await first.begin(order(fixture), as: fixture.leadIdentity).get()
        try await OrchestrationRows.turn(fixture.store, in: try #require(harness.reviewer).id, replying: Self.findings())
        await first.advance()
        try await OrchestrationRows.turn(fixture.store, in: fixture.workerChat.id, replying: "Fixed it.")

        let second = ReviewPass(store: fixture.store, seam: harness.seam())
        await second.advance()
        let record = try #require(await second.record(started.id))
        #expect(record.loop.state == .waitingForReviewer && record.loop.round == 2)
        #expect(harness.orders.count == 1)
    }

    @Test("a reviewer on the same agent and model is refused unless allowed")
    func sameModel() async throws {
        let (fixture, harness, pass) = try await setUp("pass-same")
        let same = ReviewOrder(worker: fixture.worker, reviewer: ReviewerRequest(agent: .pi, model: "gateway:p/big"))
        guard case .failure(let refusal) = await pass.begin(same, as: fixture.leadIdentity) else {
            Issue.record("the same model was allowed")
            return
        }
        #expect(refusal.reason.contains("allow_same_model"))
        #expect(harness.orders.isEmpty)
        var allowed = same
        allowed.allowsSameModel = true
        #expect((try? await pass.begin(allowed, as: fixture.leadIdentity).get()) != nil)
        #expect(ReviewSameModel.refusal(
            reviewer: ReviewerRequest(), caller: fixture.leadChat, worker: fixture.workerChat
        ) == nil)
    }
}
