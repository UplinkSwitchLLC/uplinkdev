import Foundation

extension FleetBriefing {
    public static func rows(_ input: FleetInput) -> [FleetRow] {
        var rows: [FleetRow] = []
        var owned: Set<WorkspaceID> = []
        for task in input.queue.tasks {
            let result = input.results[task.id]
            if let workspace = result?.workspaceID { owned.insert(workspace) }
            guard shows(task, result: result, since: input.since) else { continue }
            rows.append(row(task, result: result, input: input))
        }
        for turn in input.turns where !owned.contains(turn.workspace.id) && turn.endedAt >= input.since {
            rows.append(row(turn, input: input))
        }
        return rows.sorted { ($0.finishedAt ?? .distantFuture) > ($1.finishedAt ?? .distantFuture) }
    }

    static func shows(_ task: QueuedTask, result: QueuedTaskResult?, since: Date) -> Bool {
        guard task.state.isFinished else { return task.state.isLive }
        return (result?.finishedAt ?? task.updatedAt) >= since
    }

    static func row(_ task: QueuedTask, result: QueuedTaskResult?, input: FleetInput) -> FleetRow {
        let workspace = result?.workspaceID.flatMap { input.workspaces[$0] }
        let outcome = outcome(of: task, result: result)
        let gateway = max(result?.gatewayCost ?? 0, result?.workspaceID.flatMap { input.gatewaySpend[$0] } ?? 0)
        let session = result?.sessionCost ?? 0
        let forge = result?.workspaceID.flatMap { input.forges[$0] }
        return FleetRow(
            id: .task(task.id),
            taskID: task.id,
            workspaceID: result?.workspaceID,
            sessionID: result?.sessionID,
            project: input.projects[task.projectID] ?? "Unknown project",
            workspace: workspace?.name ?? result?.workspaceName ?? task.title,
            harness: harness(agent: result?.agent ?? task.launch.agent, model: result?.model ?? task.launch.model ?? task.launch.preset),
            outcome: outcome,
            outcomeLine: stateLine(task, result: result, now: input.now),
            test: testBadge(task, result: result),
            diff: result?.diff,
            diffLine: diffLine(result?.diff),
            costLine: costLine(session: session, gateway: gateway, unpriced: result?.unpriced ?? false),
            cost: session + gateway,
            reviewLine: result?.review?.sentence ?? (task.review != nil && result?.review == nil && task.state.isFinished ? "Not reviewed" : nil),
            pullRequest: pullRequestAction(forge: forge, outcome: outcome, workspace: workspace, url: result?.pullRequestURL),
            pullRequestLine: pullRequestLine(forge: forge, outcome: outcome, workspace: workspace, result: result),
            createTitle: "Create \(noun(forge?.kind))",
            baseBranch: workspace?.baseBranch ?? task.baseBranch ?? "",
            finishedAt: result?.finishedAt,
            prompt: task.prompt
        )
    }

    static func row(_ turn: FleetAgentTurn, input: FleetInput) -> FleetRow {
        let outcome: FleetOutcome = turn.isError ? .agentFailed : .agentFinished
        let gateway = input.gatewaySpend[turn.workspace.id] ?? 0
        let unpriced = turn.session.costUSD == 0 && turn.session.inputTokens + turn.session.outputTokens > 0
        let diff = QueueDiffStat(
            files: turn.workspace.changedFiles, additions: turn.workspace.additions, deletions: turn.workspace.deletions
        )
        let forge = input.forges[turn.workspace.id]
        return FleetRow(
            id: .workspace(turn.workspace.id),
            taskID: nil,
            workspaceID: turn.workspace.id,
            sessionID: turn.session.id,
            project: input.projects[turn.workspace.repoID] ?? "Unknown project",
            workspace: turn.workspace.name,
            harness: harness(agent: turn.session.agentKind, model: turn.session.model),
            outcome: outcome,
            outcomeLine: turn.isError ? "The agent stopped with an error" : "The agent finished its turn",
            test: .notRun,
            diff: diff,
            diffLine: diffLine(diff),
            costLine: costLine(session: turn.session.costUSD, gateway: gateway, unpriced: unpriced),
            cost: turn.session.costUSD + gateway,
            reviewLine: nil,
            pullRequest: pullRequestAction(forge: forge, outcome: outcome, workspace: turn.workspace, url: nil),
            pullRequestLine: pullRequestLine(forge: forge, outcome: outcome, workspace: turn.workspace, result: nil),
            createTitle: "Create \(noun(forge?.kind))",
            baseBranch: turn.workspace.baseBranch,
            finishedAt: turn.endedAt,
            prompt: turn.session.title
        )
    }

    static func outcome(of task: QueuedTask, result: QueuedTaskResult?) -> FleetOutcome {
        switch task.state {
        case .succeeded: return .succeeded
        case .failed(let reason): return .failed(reason)
        case .blocked(let reason): return .blocked(reason)
        case .cancelled: return .cancelled
        case .running where result?.needsOwnerSince != nil: return .needsOwner
        case .running, .verifying, .reviewing: return .running(task.state.name)
        case .queued, .waiting: return .queued(task.state.name)
        }
    }

    public static func totals(_ queue: TaskQueue, results: [QueuedTaskID: QueuedTaskResult], rows: [FleetRow]) -> FleetTotals {
        let shown = Set(rows.compactMap(\.taskID))
        let tasks = queue.tasks.filter { shown.contains($0.id) }
        return FleetTotals(
            green: tasks.filter { $0.state == .succeeded }.count,
            red: tasks.filter { if case .failed = $0.state { return true }; return false }.count,
            blocked: tasks.filter { if case .blocked = $0.state { return true }; return false }.count,
            running: queue.tasks.filter(\.state.isLive).count,
            queued: queue.tasks.filter { !$0.state.isFinished && !$0.state.isLive }.count,
            cost: rows.reduce(0) { $0 + $1.cost },
            lines: rows.compactMap(\.diff?.lines).reduce(0, +)
        )
    }
}
