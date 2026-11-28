import Foundation
import Testing
@testable import Core

@Suite("review loop")
struct ReviewLoopTests {
    static let major = ReviewFinding(file: "a.swift", line: 3, severity: .major, title: "wrong")
    static let nit = ReviewFinding(file: "a.swift", line: 4, severity: .nit, title: "name")

    struct Row: Sendable, CustomTestStringConvertible {
        var label: String
        var events: [ReviewLoop.Event]
        var rounds = 3
        var nitsCount = false
        var state: ReviewLoop.State
        var effect: ReviewLoop.Effect?

        var testDescription: String { label }
    }

    static let rows: [Row] = [
        Row(label: "a new loop waits for the worker", events: [], state: .waitingForWorker(round: 0), effect: nil),
        Row(label: "a request asks the reviewer for round one", events: [.reviewRequested],
            state: .waitingForReviewer, effect: .askReviewer(round: 1)),
        Row(label: "a worker at rest at the start is a request", events: [.workerFinished],
            state: .waitingForReviewer, effect: .askReviewer(round: 1)),
        Row(label: "clean in round one finishes", events: [.reviewRequested, .reviewerReplied(.clean)],
            state: .clean(rounds: 1), effect: .finish),
        Row(label: "findings go to the worker", events: [.reviewRequested, .reviewerReplied(.findings([major]))],
            state: .waitingForWorker(round: 1), effect: .sendFindings(round: 1)),
        Row(label: "the worker finishing asks for round two",
            events: [.reviewRequested, .reviewerReplied(.findings([major])), .workerFinished],
            state: .waitingForReviewer, effect: .askReviewer(round: 2)),
        Row(label: "clean in round two finishes",
            events: [.reviewRequested, .reviewerReplied(.findings([major])), .workerFinished, .reviewerReplied(.clean)],
            state: .clean(rounds: 2), effect: .finish),
        Row(label: "only nits count as clean", events: [.reviewRequested, .reviewerReplied(.findings([nit]))],
            state: .clean(rounds: 1), effect: .finish),
        Row(label: "nits count when asked", events: [.reviewRequested, .reviewerReplied(.findings([nit]))],
            nitsCount: true, state: .waitingForWorker(round: 1), effect: .sendFindings(round: 1)),
        Row(label: "findings at the cap stop the loop",
            events: [.reviewRequested, .reviewerReplied(.findings([major])), .workerFinished, .reviewerReplied(.findings([major]))],
            rounds: 2, state: .stopped(.roundLimit), effect: .finish),
        Row(label: "an unreadable reply is asked again once", events: [.reviewRequested, .reviewerReplied(.unreadable("x"))],
            state: .waitingForReviewer, effect: .askReviewerAgain(round: 1, reason: "x")),
        Row(label: "a second unreadable reply stops",
            events: [.reviewRequested, .reviewerReplied(.unreadable("x")), .reviewerReplied(.unreadable("y"))],
            state: .stopped(.unreadable("y")), effect: .finish),
        Row(label: "a reviewer failure stops", events: [.reviewRequested, .reviewerFailed("gone")],
            state: .stopped(.reviewerFailed("gone")), effect: .finish),
        Row(label: "a worker failure stops", events: [.reviewRequested, .reviewerReplied(.findings([major])), .workerFailed("died")],
            state: .stopped(.workerFailed("died")), effect: .finish),
        Row(label: "cancelling stops from any live state", events: [.cancelled],
            state: .stopped(.cancelled), effect: .finish),
        Row(label: "the limit event stops", events: [.reviewRequested, .limitReached],
            state: .stopped(.roundLimit), effect: .finish),
        Row(label: "nothing moves a finished loop", events: [.reviewRequested, .reviewerReplied(.clean), .cancelled],
            state: .clean(rounds: 1), effect: nil),
        Row(label: "a reply while the worker works is ignored",
            events: [.reviewRequested, .reviewerReplied(.findings([major])), .reviewerReplied(.clean)],
            state: .waitingForWorker(round: 1), effect: nil),
        Row(label: "the worker finishing while the reviewer works is ignored", events: [.reviewRequested, .workerFinished],
            state: .waitingForReviewer, effect: nil),
    ]

    @Test("the table", arguments: rows)
    func table(_ row: Row) throws {
        var loop = ReviewLoop(rounds: row.rounds, nitsCount: row.nitsCount)
        var last: ReviewLoop.Effect?
        for event in row.events { last = loop.handle(event) }
        #expect(loop.state == row.state)
        #expect(last == row.effect)

        let encoded = try JSONEncoder().encode(loop)
        let decoded = try JSONDecoder().decode(ReviewLoop.self, from: encoded)
        #expect(decoded == loop, "a restart in this state reads back the same loop")
    }

    @Test("the cap defaults to three and is held between one and ten")
    func cap() {
        #expect(ReviewLoop.cap(nil) == 3)
        #expect(ReviewLoop.cap(0) == 1)
        #expect(ReviewLoop.cap(25) == 10)
        #expect(ReviewLoop(rounds: 99).rounds == 10)
    }

    @Test("a record round-trips through its settings key, and the index lists it once", .tags(.persistence), .scratchDirectory)
    func persisted() async throws {
        let store = try makeTestStore("review-loop")
        var loop = ReviewLoop()
        _ = loop.handle(.reviewRequested)
        var record = ReviewLoopRecord(
            coordinator: ReviewParty(workspaceID: WorkspaceID("lead"), sessionID: SessionID("c1"), name: "lead"),
            worker: ReviewParty(workspaceID: WorkspaceID("w1"), name: "worker", agent: .pi, model: "gateway:p/big"),
            reviewer: ReviewParty(agent: .codex, model: "gpt-5.5"),
            reviewerRequest: ReviewerRequest(agent: .codex, model: "gpt-5.5"),
            brief: ReviewBrief(
                workerName: "worker", workerID: WorkspaceID("w1"), workerBranch: "b", workerBase: "main",
                workerPath: "/tmp/w1", workerAgent: "Pi", task: "do it"
            ),
            loop: loop
        )
        record.outbox = .askReviewer(round: 1)
        try await ReviewLoopStore.save(record, to: store)
        try await ReviewLoopStore.save(record, to: store)
        #expect(try await store.setting(ReviewLoopStore.key(record.id)) != nil)
        #expect(ReviewLoopStore.key(record.id) == "orchestration.review.\(record.id.rawValue)")
        let all = await ReviewLoopStore.all(in: store)
        #expect(all == [record])
        try await store.setSetting(ReviewLoopStore.roundsKey, "5")
        #expect(await ReviewLoopStore.rounds(in: store) == 5)
        try await store.setSetting(ReviewLoopStore.roundsKey, "50")
        #expect(await ReviewLoopStore.rounds(in: store) == 10)
    }
}
