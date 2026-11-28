import Foundation
import Testing
@testable import Core

@Suite("queue runner", .tags(.persistence), .scratchDirectory)
struct QueueRunnerTests {
    @Test("a green task: started, turn ends, verified, succeeded, recorded in the chat and notified")
    func green() async throws {
        let rig = try await QueueRig.make("green")
        let task = try await rig.add("Fix the totals")
        guard case .running? = await rig.state(task) else { Issue.record("not running"); return }
        #expect(await rig.effects.started.first?.prompt == "Fix the totals")
        try await rig.finishTurn(task)
        #expect(await rig.state(task) == .succeeded)
        let result = try #require(await rig.result(task))
        #expect(result.attempts.count == 1)
        #expect(result.verifiedGreen == true)
        #expect(await rig.effects.verified == ["make test"])
        let crew = try await rig.store.messages(sessionID: try await rig.chat(task)).filter { $0.kind == .crew }
        #expect(crew.count == 1)
        #expect(await rig.effects.notices.map(\.kind) == [.succeeded])
        #expect(await rig.effects.opened.isEmpty)
    }

    @Test("red then green: the failing output goes back to the same chat and the retry passes")
    func retry() async throws {
        let rig = try await QueueRig.make("retry")
        await rig.effects.script([1, 0])
        let task = try await rig.add("Fix the totals", retries: 2)
        try await rig.finishTurn(task)
        guard case .running? = await rig.state(task) else { Issue.record("not sent back"); return }
        let chat = try await rig.chat(task)
        let pending = try await rig.store.pendingDeliveries(sessionID: chat)
        #expect(pending.count == 1)
        #expect(pending.first?.body.contains("expected 3, got 4") == true)
        #expect(pending.first?.body.contains("attempt 1 of 3") == true)
        #expect(await rig.effects.woken.contains(chat))
        #expect(await rig.effects.started.count == 1)
        try await rig.finishTurn(task)
        #expect(await rig.state(task) == .succeeded)
        #expect(await rig.result(task)?.attempts.map(\.exitStatus) == [1, 0])
    }

    @Test("retries exhausted: the task fails with the last exit status")
    func exhausted() async throws {
        let rig = try await QueueRig.make("exhausted")
        await rig.effects.script([1, 2])
        let task = try await rig.add("Fix the totals", retries: 1)
        try await rig.finishTurn(task)
        try await rig.finishTurn(task)
        #expect(await rig.state(task) == .failed(reason: "Verification failed 2 times, and the last time it exited 2."))
        #expect(await rig.result(task)?.failure == .verification)
        #expect(await rig.effects.notices.last?.kind == .failed)
    }

    @Test("a failed dependency blocks its dependants; a green one lets them start")
    func chain() async throws {
        let rig = try await QueueRig.make("chain", settings: QueueSettings(maxConcurrent: 4))
        await rig.effects.script([1])
        let first = try await rig.add("First")
        let second = try await rig.add("Second", after: [first])
        let third = try await rig.add("Third", after: [second])
        #expect(await rig.state(second) == .waiting(on: .dependencies([first.id])))
        #expect(await rig.effects.started.count == 1)
        try await rig.finishTurn(first)
        guard case .failed? = await rig.state(first) else { Issue.record("first did not fail"); return }
        #expect(await rig.state(second) == .blocked(reason: "It depends on 'First', which failed."))
        #expect(await rig.state(third) == .blocked(reason: "It depends on 'Second', which is blocked."))

        let green = try await QueueRig.make("chain-green")
        let one = try await green.add("One")
        let two = try await green.add("Two", after: [one])
        try await green.finishTurn(one)
        guard case .running? = await green.state(two) else { Issue.record("the dependant did not start"); return }
    }

    @Test("two at once with a limit of two, and the third waits for a slot")
    func concurrency() async throws {
        let rig = try await QueueRig.make("concurrent")
        let a = try await rig.add("A")
        let b = try await rig.add("B")
        let c = try await rig.add("C")
        #expect(await rig.state(c) == .queued)
        #expect(await rig.effects.started.count == 2)
        try await rig.finishTurn(a)
        guard case .running? = await rig.state(c) else { Issue.record("the third did not start"); return }
        guard case .running? = await rig.state(b) else { Issue.record("b stopped"); return }
    }

    @Test("a permission ask parks the task as needing the owner, notifies once and frees the slot after the wait")
    func needsOwner() async throws {
        let rig = try await QueueRig.make("owner", settings: QueueSettings(maxConcurrent: 1))
        let a = try await rig.add("A")
        let b = try await rig.add("B")
        try await rig.store.update(sessionID: try await rig.chat(a)) { $0.apply(.turnStarted); $0.apply(.blocked) }
        await rig.tick()
        await rig.tick()
        #expect(await rig.result(a)?.needsOwnerSince != nil)
        #expect(await rig.effects.notices.filter { $0.kind == .needsOwner }.count == 1)
        #expect(await rig.state(b) == .queued)
        rig.clock.advance(QueueSettings.defaultOwnerWait + 1)
        await rig.tick()
        guard case .running? = await rig.state(b) else { Issue.record("the slot was not freed"); return }
        guard case .running? = await rig.state(a) else { Issue.record("a moved on without its owner"); return }
    }

    @Test("a Claude limit with a healthy member waits for the pool's move and carries on after the re-sent turn")
    func limitMoved() async throws {
        let rig = try await QueueRig.make("moved")
        var pool = ClaudeAccountPool(rotation: .ask)
        pool.set(AgentAccountID("one"), member: true, of: .initial)
        pool.set(AgentAccountID("two"), member: true, of: .initial)
        pool.recordLimit(on: AgentAccountID("one"), cliReset: rig.clock.now.addingTimeInterval(3_600), quotaReset: nil, at: rig.clock.now)
        try await pool.save(to: rig.store)
        try await rig.effects.use(agent: .claudeCode, model: "opus", account: AgentAccountID("one"))
        let task = try await rig.add("A")
        try await rig.limitTurn(task)
        guard case .running? = await rig.state(task) else { Issue.record("not waiting for the move"); return }
        #expect(await rig.result(task)?.limitMoveSince != nil)
        let chat = try await rig.chat(task)
        try await rig.store.update(sessionID: chat, accountID: AgentAccountID("two"))
        _ = try await rig.store.enqueueDelivery(InterruptedTurnResume.delivery(for: chat))
        try await rig.finishTurn(task)
        #expect(await rig.state(task) == .succeeded)
        #expect(await rig.result(task)?.limitMoveSince == nil)
        #expect(pool.cooldown(of: AgentAccountID("one"), at: rig.clock.now) != nil)
    }

    @Test("every member limited parks the task until the earliest reset, another task runs, and the reset re-sends the turn")
    func limitParked() async throws {
        let rig = try await QueueRig.make("parked")
        var pool = ClaudeAccountPool(rotation: .automatic)
        pool.set(AgentAccountID("one"), member: true, of: .initial)
        pool.set(AgentAccountID("two"), member: true, of: .initial)
        pool.recordLimit(on: AgentAccountID("one"), cliReset: rig.clock.now.addingTimeInterval(3_600), quotaReset: nil, at: rig.clock.now)
        pool.recordLimit(on: AgentAccountID("two"), cliReset: rig.clock.now.addingTimeInterval(900), quotaReset: nil, at: rig.clock.now)
        try await rig.effects.use(agent: .claudeCode, model: "opus", account: AgentAccountID("one"))
        let task = try await rig.add("A")
        try await pool.save(to: rig.store)
        let reset = rig.clock.now.addingTimeInterval(900)
        try await rig.limitTurn(task)
        #expect(await rig.state(task) == .waiting(on: .accountReset(reset)))
        let other = try await rig.add("B", launch: QueuedLaunch(agent: .codex, model: "gpt-5.5"))
        guard case .running? = await rig.state(other) else { Issue.record("the Codex task did not run"); return }
        let claude = try await rig.add("C")
        #expect(await rig.state(claude) == .queued)
        rig.clock.advance(901)
        try await rig.finishTurn(other)
        guard case .running? = await rig.state(task) else { Issue.record("not resumed"); return }
        let pending = try await rig.store.pendingDeliveries(sessionID: try await rig.chat(task))
        #expect(pending.map(\.kind) == [.interruptedTurnResume])
    }

    @Test("a limit on a gateway model is never moved: the task fails")
    func limitGateway() async throws {
        let rig = try await QueueRig.make("gateway")
        try await rig.effects.use(agent: .claudeCode, model: "gateway:big", account: AgentAccountID("one"))
        let task = try await rig.add("A")
        try await rig.limitTurn(task)
        guard case .failed(let reason)? = await rig.state(task) else { Issue.record("not failed"); return }
        #expect(reason.contains("gateway model is never moved"))
    }

    @Test("a gateway budget refusal fails the task and stops the queue")
    func budget() async throws {
        let rig = try await QueueRig.make("budget", settings: QueueSettings(maxConcurrent: 1))
        let task = try await rig.add("A")
        let waiting = try await rig.add("B")
        let chat = try await rig.chat(task)
        let sentence = GatewayBudgetVerdict.workspaceExhausted(spent: 5, limit: 5).sentence
        try await rig.store.appendNext(sessionID: chat, kind: .result, payload: OrchestrationRows.result(subtype: "error", isError: true, summary: sentence))
        await rig.tick()
        #expect(await rig.result(task)?.failure == .gatewayBudget)
        #expect(await rig.state(waiting) == .queued)
        guard case .gatewayBudget? = await rig.runner.snapshot().halt else { Issue.record("not halted"); return }
        rig.clock.advance(1)
        await rig.runner.resume()
        await rig.tick()
        guard case .running? = await rig.state(waiting) else { Issue.record("resume did not start it"); return }
    }

    @Test("the spend ceiling stops new starts")
    func spendCeiling() async throws {
        let rig = try await QueueRig.make("ceiling", settings: QueueSettings(maxConcurrent: 1, spendCeiling: 1))
        let task = try await rig.add("A")
        let next = try await rig.add("B")
        try await rig.store.update(sessionID: try await rig.chat(task)) { $0.costUSD = 1.5 }
        try await rig.finishTurn(task)
        #expect(await rig.state(next) == .queued)
        #expect(await rig.runner.snapshot().halt == .spendCeiling(spent: 1.5, limit: 1))
    }

    @Test("the failure breaker stops the queue after N red tasks in a row")
    func breaker() async throws {
        let rig = try await QueueRig.make("breaker", settings: QueueSettings(maxConcurrent: 1, failureBreaker: 2))
        await rig.effects.script([1, 1])
        let a = try await rig.add("A")
        let b = try await rig.add("B")
        let c = try await rig.add("C")
        try await rig.finishTurn(a)
        try await rig.finishTurn(b)
        #expect(await rig.state(c) == .queued)
        #expect(await rig.runner.snapshot().halt == .failureBreaker(2))
        #expect(await rig.effects.notices.contains { $0.kind == .halted })
    }

    @Test("outside the time window nothing starts")
    func window() async throws {
        let rig = try await QueueRig.make("window")
        let hour = Calendar.current.component(.hour, from: rig.clock.now)
        let settings = QueueSettings(window: QueueWindow(startHour: (hour + 2) % 24, endHour: (hour + 4) % 24))
        await rig.runner.update(settings)
        let task = try await rig.add("A")
        #expect(await rig.state(task) == .queued)
        rig.clock.advance(2 * 3_600)
        await rig.tick()
        guard case .running? = await rig.state(task) else { Issue.record("did not start in the window"); return }
    }

    @Test("a review after a green verification, then verified again, and a draft opened when asked")
    func reviewed() async throws {
        let rig = try await QueueRig.make("reviewed")
        let task = try await rig.add("A", review: true, pr: true)
        try await rig.finishTurn(task)
        #expect(await rig.state(task) == .reviewing(round: 1))
        await rig.effects.finishReview(clean: true)
        await rig.tick()
        #expect(await rig.state(task) == .succeeded)
        #expect(await rig.effects.verified.count == 2)
        let result = try #require(await rig.result(task))
        #expect(result.review?.clean == true)
        #expect(result.pullRequestURL == "https://gitlab.com/o/r/-/merge_requests/7")
        #expect(await rig.effects.opened.first?.1.contains("## Review") == true)
    }

    @Test("a refused start fails the task with the refusal")
    func refusedStart() async throws {
        let rig = try await QueueRig.make("refused")
        await rig.effects.refuse("no worktree")
        let task = try await rig.add("A")
        #expect(await rig.state(task) == .failed(reason: "no worktree"))
    }

    @Test("cancel in every state, and a finished task refuses it")
    func cancel() async throws {
        let rig = try await QueueRig.make("cancel", settings: QueueSettings(maxConcurrent: 1))
        let running = try await rig.add("Running")
        let queued = try await rig.add("Queued")
        let waiting = try await rig.add("Waiting", after: [queued])
        #expect(await rig.state(waiting) == .waiting(on: .dependencies([queued.id])))
        _ = await rig.runner.cancel(waiting.id)
        _ = await rig.runner.cancel(queued.id)
        #expect(await rig.state(waiting) == .cancelled)
        #expect(await rig.state(queued) == .cancelled)
        let chat = try await rig.chat(running)
        _ = await rig.runner.cancel(running.id)
        #expect(await rig.state(running) == .cancelled)
        #expect(await rig.effects.stopped == [chat])
        #expect(await rig.runner.cancel(running.id) == .failure(.finished(running.id)))

        let other = try await QueueRig.make("cancel-live")
        let verifying = try await other.add("Verifying")
        let reviewing = try await other.add("Reviewing", verify: nil, review: true)
        try await other.finishTurn(reviewing)
        #expect(await other.state(reviewing) == .reviewing(round: 1))
        _ = await other.runner.cancel(reviewing.id)
        #expect(await other.state(reviewing) == .cancelled)
        #expect(await other.effects.stoppedReviews.count == 1)
        var queue = await QueueStore.load(from: other.store)
        queue.apply(.turnEnded(attempt: 1), to: verifying.id, at: other.clock.now)
        try await QueueStore.save(queue, to: other.store)
        let fresh = other.restarted()
        _ = await fresh.runner.cancel(verifying.id)
        #expect(await fresh.state(verifying) == .cancelled)

        let parkedRig = try await QueueRig.make("cancel-parked")
        var pool = ClaudeAccountPool(rotation: .off)
        pool.recordLimit(on: AgentAccountID("one"), cliReset: parkedRig.clock.now.addingTimeInterval(60), quotaReset: nil, at: parkedRig.clock.now)
        try await pool.save(to: parkedRig.store)
        try await parkedRig.effects.use(agent: .claudeCode, model: "opus", account: AgentAccountID("one"))
        let parked = try await parkedRig.add("Parked")
        try await parkedRig.limitTurn(parked)
        guard case .waiting(.accountReset)? = await parkedRig.state(parked) else { Issue.record("not parked"); return }
        _ = await parkedRig.runner.cancel(parked.id)
        #expect(await parkedRig.state(parked) == .cancelled)
    }

    @Test("a restart while running with the turn cut short asks the agent to carry on")
    func restartRunning() async throws {
        let rig = try await QueueRig.make("restart-running")
        let task = try await rig.add("A")
        let chat = try await rig.chat(task)
        let again = rig.restarted()
        await again.tick()
        let pending = try await again.store.pendingDeliveries(sessionID: chat)
        #expect(pending.map(\.body) == [InterruptedTurnResume.didNotFinishInstruction])
        try await again.finishTurn(task)
        #expect(await again.state(task) == .succeeded)
    }

    @Test("a restart while running with the turn ended while away picks up the result")
    func restartEnded() async throws {
        let rig = try await QueueRig.make("restart-ended")
        let task = try await rig.add("A")
        try await OrchestrationRows.turn(rig.store, in: try await rig.chat(task), replying: "Done")
        let again = rig.restarted()
        await again.tick()
        #expect(await again.state(task) == .succeeded)
        #expect(try await again.store.pendingDeliveries(sessionID: try await rig.chat(task)).isEmpty)
    }

    @Test("a restart while verifying runs the verification again")
    func restartVerifying() async throws {
        let rig = try await QueueRig.make("restart-verifying")
        let task = try await rig.add("A")
        var queue = await QueueStore.load(from: rig.store)
        queue.apply(.turnEnded(attempt: 1), to: task.id, at: rig.clock.now)
        try await QueueStore.save(queue, to: rig.store)
        let again = rig.restarted()
        await again.tick()
        #expect(await again.state(task) == .succeeded)
        #expect(await rig.effects.verified == ["make test"])
    }

    @Test("a restart while reviewing follows the same review")
    func restartReviewing() async throws {
        let rig = try await QueueRig.make("restart-reviewing")
        let task = try await rig.add("A", review: true)
        try await rig.finishTurn(task)
        #expect(await rig.state(task) == .reviewing(round: 1))
        let again = rig.restarted()
        await again.tick()
        #expect(await again.state(task) == .reviewing(round: 1))
        await rig.effects.finishReview(clean: false)
        await again.tick()
        #expect(await again.state(task) == .succeeded)
        #expect(await again.result(task)?.review?.clean == false)
    }

    @Test("a restart when the workspace is gone fails the task")
    func restartGone() async throws {
        let rig = try await QueueRig.make("restart-gone")
        let task = try await rig.add("A")
        let workspace = try #require(await rig.result(task)?.workspaceID)
        try await rig.store.update(workspaceID: workspace) { $0.state = .archived }
        let again = rig.restarted()
        await again.tick()
        #expect(await again.state(task) == .failed(reason: QueueRecovery.workspaceGone))
    }

    @Test("a task added by an orchestrator never starts wider than its ceiling")
    func ceiling() async throws {
        let rig = try await QueueRig.make("ceiling-start")
        let task = QueuedTask(
            projectID: rig.repo.id, prompt: "A", launch: QueuedLaunch(permissionMode: .bypassPermissions),
            permissionCeiling: .acceptEdits
        )
        _ = await rig.runner.add(task)
        #expect(await rig.effects.started.first?.permissionMode == .acceptEdits)
    }
}
