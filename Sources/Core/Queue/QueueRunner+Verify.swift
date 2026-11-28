import Foundation

extension QueueRunner {
    func verify(_ task: QueuedTask, attempt: Int) async {
        guard let verification = task.verification, !verifyingNow.contains(task.id) else { return }
        guard let workspaceID = result(task.id).workspaceID,
              let workspace = try? await store.workspace(id: workspaceID), workspace.state != .archived
        else { return await fail(task.id, QueueRecovery.workspaceGone, kind: .verification) }
        verifyingNow.insert(task.id)
        let started = clock()
        let effects = effects
        let id = task.id
        verifications[id] = Task {
            let outcome = await effects.verify(verification.command, in: workspace, timeout: verification.timeoutSeconds)
            await self.verified(id, attempt: attempt, outcome: outcome, started: started)
        }
    }

    func verified(_ id: QueuedTaskID, attempt: Int, outcome: WorkspaceRunOutcome, started: Date) async {
        defer {
            verifyingNow.remove(id)
            verifications[id] = nil
        }
        guard let task = queue.task(id), task.state == .verifying(attempt: attempt) else { return }
        var result = result(id)
        let record = QueueAttempt.of(outcome, number: attempt, startedAt: started, endedAt: clock())
        result.attempts.append(record)
        await save(result)
        if let chat = result.sessionID {
            let row = WorkspaceRun.record(outcome, by: Self.runnerName)
            if let payload = try? row.payload() {
                _ = try? await store.appendNext(sessionID: chat, kind: .crew, payload: payload)
            }
        }
        if record.passed {
            if task.review != nil, result.review == nil {
                await startReview(task)
            } else {
                await succeed(id)
            }
        } else if attempt <= task.maxRetries, let chat = result.sessionID, let workspace = result.workspaceID {
            let text = QueueRetryPrompt.text(task.verification?.command ?? outcome.command, outcome: outcome, attempt: attempt, of: task.maxRetries + 1)
            guard await send(Delivery(targetSessionID: chat, kind: .owner, body: text), on: &result) else {
                return await fail(id, "UplinkDev could not put the failing output in the chat.", kind: .verification)
            }
            result.note(QueueRetryPrompt.noted(attempt: attempt, of: task.maxRetries + 1))
            await save(result)
            queue.apply(.retrying(workspace), to: id, at: clock())
            await saveQueue()
        } else {
            await fail(id, QueueRetryPrompt.exhausted(record, attempts: attempt), kind: .verification)
        }
        followUp = Task { await self.advance() }
    }

    func startReview(_ task: QueuedTask) async {
        guard let request = task.review, let workspaceID = result(task.id).workspaceID,
              let workspace = try? await store.workspace(id: workspaceID)
        else { return await fail(task.id, QueueRecovery.workspaceGone, kind: .review) }
        let order = ReviewOrder(worker: workspace, reviewer: request.reviewer, rounds: request.maxRounds)
        switch await effects.beginReview(order) {
        case .failure(let refusal):
            await fail(task.id, "The review could not start: \(refusal.reason)", kind: .review)
        case .success(let loop):
            var result = result(task.id)
            result.review = QueueReviewRecord(loopID: loop, rounds: 1)
            await save(result)
            queue.apply(.reviewStarted(round: 1), to: task.id, at: clock())
            await saveQueue()
        }
    }

    func stepReview(_ task: QueuedTask) async {
        var result = result(task.id)
        guard let loop = result.review?.loopID, let record = await effects.review(loop) else { return }
        let round = max(record.loop.round, 1)
        guard record.loop.isFinished else {
            if case .reviewing(let current) = task.state, current != round {
                result.review?.rounds = round
                await save(result)
                queue.apply(.reviewStarted(round: round), to: task.id, at: clock())
                await saveQueue()
            }
            return
        }
        result.review = QueueReviewRecord.of(record)
        await save(result)
        if task.verification != nil {
            let attempt = result.attempts.count + 1
            queue.apply(.reviewEnded(attempt: attempt), to: task.id, at: clock())
            await saveQueue()
            if let current = queue.task(task.id) { await verify(current, attempt: attempt) }
        } else {
            await succeed(task.id)
        }
    }
}

extension QueueReviewRecord {
    public static func of(_ record: ReviewLoopRecord) -> QueueReviewRecord {
        var review = QueueReviewRecord(loopID: record.id, rounds: max(record.loop.round, 1))
        switch record.loop.state {
        case .clean(let rounds):
            review.rounds = rounds
            review.clean = true
            review.sentence = rounds == 1 ? "Clean after 1 round." : "Clean after \(rounds) rounds."
        case .stopped(.roundLimit):
            review.clean = false
            review.openFindings = record.loop.findings.count
            review.sentence = "\(Counted.of(review.openFindings, "open finding")) after \(Counted.of(review.rounds, "round"))."
        case .stopped:
            review.clean = false
            review.openFindings = record.loop.findings.count
            review.sentence = ReviewLoopSummary.stateLine(record) + "."
        case .waitingForReviewer, .waitingForWorker:
            break
        }
        return review
    }
}
