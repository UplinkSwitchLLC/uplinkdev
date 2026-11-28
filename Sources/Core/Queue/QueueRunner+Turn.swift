import Foundation

extension QueueRunner {
    func step(_ id: QueuedTaskID) async {
        guard let task = queue.task(id) else { return }
        await refreshCost(id)
        switch task.state {
        case .running(let workspace): await stepTurn(task, workspace: workspace)
        case .verifying(let attempt): if !verifyingNow.contains(id) { await verify(task, attempt: attempt) }
        case .reviewing: await stepReview(task)
        case .queued, .waiting, .succeeded, .failed, .blocked, .cancelled: return
        }
    }

    func chat(of id: QueuedTaskID, in workspace: WorkspaceID) async -> SessionID? {
        var result = result(id)
        if let known = result.sessionID { return known }
        guard let row = try? await store.workspace(id: workspace),
              let found = try? await WorkspaceRun.chat(in: row, store: store)
        else { return nil }
        result.sessionID = found.id
        result.agent = found.agentKind
        result.model = found.model
        result.costAtStart = found.costUSD
        await save(result)
        return found.id
    }

    func stepTurn(_ task: QueuedTask, workspace: WorkspaceID) async {
        guard let chat = await chat(of: task.id, in: workspace) else {
            if (try? await store.workspace(id: workspace)) == nil {
                await fail(task.id, QueueRecovery.workspaceGone, kind: .agent)
            }
            return
        }
        var result = result(task.id)
        let rest = await ChatRest.read(
            chat, after: result.waitingAfterSeq, delivery: result.delivery, needsResult: true, store: store
        )
        switch rest {
        case .busy:
            if result.needsOwnerSince != nil {
                result.needsOwnerSince = nil
                await save(result)
            }
            if result.limitMoveSince != nil, let session = try? await store.session(id: chat), !session.state.isMidTurn,
               ((try? await store.pendingDeliveries(sessionID: chat)) ?? []).isEmpty {
                await handleLimit(task, session: session)
            }
        case .waitingOnOwner:
            guard result.needsOwnerSince == nil else { return }
            result.needsOwnerSince = clock()
            result.note(FleetBriefing.needsOwnerSentence)
            await save(result)
            await effects.notify(QueueNotice(
                kind: .needsOwner, task: task.id, workspaceID: workspace, sessionID: chat, title: task.title,
                sentence: FleetBriefing.needsOwnerSentence
            ))
        case .gone:
            await fail(task.id, QueueRecovery.workspaceGone, kind: .agent)
        case .stoppedByOwner:
            await fail(task.id, "The owner stopped the agent before its turn finished.", kind: .agent)
        case .messageCancelled:
            await fail(task.id, "The message the queue put in the chat was taken out before it was sent.", kind: .agent)
        case .atRest, .failed:
            result.needsOwnerSince = nil
            await save(result)
            guard let session = try? await store.session(id: chat) else { return }
            if let end = try? await ClaudeAccountPool.readTurnEnd(sessionID: chat, in: store), end.cause == .usageLimit {
                return await handleLimit(task, session: session)
            }
            if case .failed(let reason) = rest {
                let summary = await lastSummary(of: chat) ?? reason
                if QueueLimit.isGatewayBudgetStop(summary) {
                    return await fail(task.id, QueueLimit.budgetSentence(summary), kind: .gatewayBudget)
                }
                return await fail(task.id, "The agent's turn failed: \(reason)", kind: .agent)
            }
            result.limitMoveSince = nil
            await save(result)
            await turnFinished(task)
        }
    }

    func lastSummary(of chat: SessionID) async -> String? {
        guard let row = try? await store.latestMessage(sessionID: chat, kind: .result),
              case .result(let ended)? = AgentEvent.decode(line: String(decoding: row.payload, as: UTF8.self))
        else { return nil }
        return ended.summary
    }

    func handleLimit(_ task: QueuedTask, session: Session) async {
        var result = result(task.id)
        let decision = QueueLimit.decide(
            agent: session.agentKind, model: session.model, account: session.accountID,
            pool: await ClaudeAccountPool.load(from: store), movesOnLimit: queue.settings.movesOnLimit,
            moveStartedAt: result.limitMoveSince, now: clock()
        )
        let latest = (try? await store.latestMessage(sessionID: session.id, kind: .result))?.seq
        result.waitingAfterSeq = latest ?? result.waitingAfterSeq
        result.delivery = nil
        switch decision {
        case .awaitMove:
            guard result.limitMoveSince == nil else { return }
            result.limitMoveSince = clock()
            result.note("The turn stopped on a Claude usage limit, so the queue moves it to another account in the pool.")
            await save(result)
        case .park(let until):
            result.limitMoveSince = nil
            result.note(FleetBriefing.parkedSentence(until: until, now: clock()))
            await save(result)
            queue.apply(.parked(until: until), to: task.id, at: clock())
            await saveQueue()
        case .fail(let sentence):
            await save(result)
            await fail(task.id, sentence, kind: .agent)
        }
    }

    func turnFinished(_ task: QueuedTask) async {
        let result = result(task.id)
        if task.verification != nil {
            let attempt = result.attempts.count + 1
            queue.apply(.turnEnded(attempt: attempt), to: task.id, at: clock())
            await saveQueue()
            await verify(task, attempt: attempt)
        } else if task.review != nil, result.review == nil {
            await startReview(task)
        } else {
            await succeed(task.id)
        }
    }
}
