import Foundation

extension QueueRunner {
    func begin(_ id: QueuedTaskID) async {
        guard let task = queue.task(id), task.state == .queued else { return }
        var result = QueuedTaskResult(id: id)
        result.startedAt = clock()
        guard let project = try? await store.repo(id: task.projectID) else {
            await save(result)
            return await fail(id, "Its project is no longer in UplinkDev.", kind: .start)
        }
        let choice: WorkspaceStartChoice
        switch task.launch.resolved(in: await ModelPresetList.load(from: store)) {
        case .failure(let trouble):
            await save(result)
            return await fail(id, trouble.sentence, kind: .start)
        case .success(let resolved): choice = resolved
        }
        let agent = choice.agent ?? .claudeCode
        let order = AgentWorkspaceOrder(
            prompt: task.prompt,
            name: WorkspaceName.given(task.title),
            source: .newBranch(from: task.baseBranch),
            agent: choice.agent,
            model: choice.model,
            effort: choice.effort,
            permissionMode: task.cappedMode(choice.permissionMode, on: agent),
            preset: choice.preset
        )
        await save(result)
        let summary: StartedWorkspaceSummary
        switch await effects.start(order, in: project) {
        case .refused(let refusal): return await fail(id, refusal.sentence, kind: .start)
        case .alreadyStarted(let existing):
            summary = StartedWorkspaceSummary(
                workspaceID: existing.id, name: existing.name, branch: existing.branch, path: existing.path
            )
        case .started(let started): summary = started
        }
        result.workspaceID = summary.workspaceID
        result.workspaceName = summary.name
        result.agent = agent
        result.model = choice.model
        if let note = summary.note { result.note(note) }
        if let workspace = try? await store.workspace(id: summary.workspaceID),
           let chat = try? await WorkspaceRun.chat(in: workspace, store: store) {
            result.sessionID = chat.id
            result.agent = chat.agentKind
            result.model = chat.model
            result.costAtStart = chat.costUSD
        }
        await save(result)
        queue.apply(.started(summary.workspaceID), to: id, at: clock())
        await saveQueue()
    }

    func resumeParked(_ id: QueuedTaskID) async {
        guard let task = queue.task(id), case .waiting(.accountReset) = task.state else { return }
        var result = result(id)
        guard let workspace = result.workspaceID, let chat = result.sessionID else {
            return await fail(id, QueueRecovery.workspaceGone, kind: .agent)
        }
        guard await send(InterruptedTurnResume.delivery(for: chat), on: &result) else {
            return await fail(id, "UplinkDev could not put the resume in the chat after the account reset.", kind: .agent)
        }
        result.note("The account's limit reset, so the interrupted turn was sent again.")
        await save(result)
        queue.apply(.resumed(workspace), to: id, at: clock())
        await saveQueue()
    }

    func send(_ delivery: Delivery, on result: inout QueuedTaskResult) async -> Bool {
        do {
            let marker = try await store.nextSeq(sessionID: delivery.targetSessionID) - 1
            let queued = try await store.enqueueDelivery(delivery)
            result.waitingAfterSeq = marker
            result.delivery = queued.id
            result.needsOwnerSince = nil
            await save(result)
            await effects.wake(delivery.targetSessionID)
            return true
        } catch {
            return false
        }
    }

    func recover() async {
        for task in queue.tasks where task.state.isLive {
            var result = result(task.id)
            var workspace: Workspace?
            if let id = result.workspaceID { workspace = try? await store.workspace(id: id) }
            var chat: Session?
            if let id = result.sessionID { chat = try? await store.session(id: id) }
            var facts = QueueRecovery.Facts(
                workspaceExists: workspace.map { $0.state != .archived } ?? false,
                chatExists: chat.map { $0.archivedAt == nil } ?? false
            )
            if let chat {
                facts.midTurn = chat.state.isMidTurn
                facts.messageWaiting = !((try? await store.pendingDeliveries(sessionID: chat.id)) ?? []).isEmpty
                let ended = (try? await store.latestMessage(sessionID: chat.id, kind: .result))?.seq ?? -1
                facts.endedAfterMarker = ended > (result.waitingAfterSeq ?? -1)
            }
            switch QueueRecovery.decide(task.state, facts: facts) {
            case .carryOn, .verifyAgain:
                continue
            case .fail(let sentence):
                await fail(task.id, sentence, kind: .agent)
            case .resend:
                guard let chat else { continue }
                let resend = InterruptedTurnResume.delivery(for: chat.id, instruction: InterruptedTurnResume.didNotFinishInstruction)
                if await send(resend, on: &result) {
                    result.note("UplinkDev was closed during the turn, so the queue asked the agent to carry on.")
                    await save(result)
                }
            }
        }
    }
}
