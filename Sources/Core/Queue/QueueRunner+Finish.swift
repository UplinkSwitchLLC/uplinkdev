import Foundation

extension QueueRunner {
    func succeed(_ id: QueuedTaskID) async {
        guard let task = queue.task(id), task.state.isLive else { return }
        await refreshCost(id)
        var result = result(id)
        result.finishedAt = clock()
        result.diff = await diffStat(of: result.workspaceID) ?? result.diff
        await save(result)
        queue.apply(.succeeded, to: id, at: clock())
        await saveQueue()
        if task.openPullRequest, let workspaceID = result.workspaceID,
           let workspace = try? await store.workspace(id: workspaceID) {
            let checks = await VisualCheckShelf().report(for: workspace, store: store)
            let body = FleetBriefing.pullRequestBody(task: task, result: result, extra: checks)
            switch await effects.openPullRequest(in: workspace, title: task.title, body: body) {
            case .success(let url): result.pullRequestURL = url
            case .failure(let trouble): result.pullRequestTrouble = trouble.sentence
            }
            await save(result)
        }
        await effects.notify(QueueNotice(
            kind: .succeeded, task: id, workspaceID: result.workspaceID, sessionID: result.sessionID, title: task.title,
            sentence: FleetBriefing.succeededSentence(result)
        ))
    }

    func fail(_ id: QueuedTaskID, _ sentence: String, kind: QueueFailureKind) async {
        guard let task = queue.task(id), !task.state.isFinished else { return }
        await refreshCost(id)
        var result = result(id)
        result.failure = kind
        result.finishedAt = clock()
        result.note(sentence)
        result.diff = await diffStat(of: result.workspaceID) ?? result.diff
        await save(result)
        queue.apply(.failed(sentence), to: id, at: clock())
        await saveQueue()
        await effects.notify(QueueNotice(
            kind: .failed, task: id, workspaceID: result.workspaceID, sessionID: result.sessionID, title: task.title,
            sentence: sentence
        ))
    }

    func diffStat(of workspaceID: WorkspaceID?) async -> QueueDiffStat? {
        guard let workspaceID, let workspace = try? await store.workspace(id: workspaceID) else { return nil }
        guard case .success(let tree) = await WorkspaceStatusReport.tree(of: workspace) else {
            guard workspace.changedFiles + workspace.additions + workspace.deletions > 0 else { return nil }
            return QueueDiffStat(files: workspace.changedFiles, additions: workspace.additions, deletions: workspace.deletions)
        }
        return QueueDiffStat(files: tree.files, additions: tree.additions, deletions: tree.deletions)
    }

    func refreshCost(_ id: QueuedTaskID) async {
        var result = result(id)
        guard let chat = result.sessionID, let session = try? await store.session(id: chat) else { return }
        var cost = max(session.costUSD - result.costAtStart, 0)
        if let loop = result.review?.loopID, let reviewer = await effects.review(loop)?.reviewer.sessionID,
           let row = try? await store.session(id: reviewer) {
            cost += row.costUSD
        }
        let ledger = GatewayBudgetLedger.decode(try? await store.setting(GatewayBudgetLedger.settingKey))
        let gateway = result.workspaceID.map { QueueSpendReading.gateway(ledger, workspace: $0, since: result.startedAt) } ?? 0
        let unpriced = session.costUSD == 0 && session.inputTokens + session.outputTokens > 0
        guard cost != result.sessionCost || gateway != result.gatewayCost || unpriced != result.unpriced else { return }
        result.sessionCost = cost
        result.gatewayCost = gateway
        result.unpriced = unpriced
        await save(result)
    }
}
