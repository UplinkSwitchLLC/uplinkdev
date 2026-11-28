import Foundation

extension FleetBriefing {
    public static func gather(_ snapshot: QueueSnapshot, store: Store, now: Date, forges: [WorkspaceID: FleetForge] = [:]) async -> FleetInput {
        let since = snapshot.queue.settings.lastSeen ?? .distantPast
        let repos = (try? await store.repos()) ?? []
        var workspaces: [WorkspaceID: Workspace] = [:]
        for workspace in (try? await store.workspaces(includeArchived: true)) ?? [] { workspaces[workspace.id] = workspace }
        let ledger = GatewayBudgetLedger.decode(try? await store.setting(GatewayBudgetLedger.settingKey))
        var turns: [FleetAgentTurn] = []
        var spend: [WorkspaceID: Double] = [:]
        for workspace in workspaces.values where workspace.state != .archived {
            guard let chat = try? await WorkspaceRun.chat(in: workspace, store: store),
                  !chat.state.isMidTurn,
                  let ended = try? await store.latestMessage(sessionID: chat.id, kind: .result), ended.createdAt >= since
            else { continue }
            var isError = chat.state == .failed
            if case .result(let result)? = AgentEvent.decode(line: String(decoding: ended.payload, as: UTF8.self)) {
                isError = isError || result.isError
            }
            turns.append(FleetAgentTurn(workspace: workspace, session: chat, endedAt: ended.createdAt, isError: isError))
            spend[workspace.id] = QueueSpendReading.gateway(ledger, workspace: workspace.id, since: since == .distantPast ? nil : since)
        }
        return FleetInput(
            queue: snapshot.queue, results: snapshot.results,
            projects: Dictionary(repos.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
            workspaces: workspaces, turns: turns, forges: forges, gatewaySpend: spend, since: since, now: now
        )
    }

    public static func forge(for workspace: Workspace) async -> FleetForge {
        let kind = await Forge.repository(forDirectory: workspace.path)?.kind
        guard kind != nil else { return FleetForge(kind: nil) }
        let existing = try? await ForgePullRequests.pullRequest(for: workspace, maxAge: .seconds(60))
        return FleetForge(kind: kind, pullRequest: existing.flatMap { $0 })
    }
}
