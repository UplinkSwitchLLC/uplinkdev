import Foundation

public enum QueueOrder {
    public enum Caller: Sendable, Equatable {
        case owner
        case orchestrator(WorkspaceID, project: RepoID, authority: ChildPermissionCeiling.Authority)
    }

    public static let workspaceRefusal =
        "Only a project's orchestrator may add work to the overnight queue from a workspace. Ask the owner, or start "
            + "a workspace with workspace_start."

    public static let publishRefusal =
        "open_pull_request is the owner's to set: opening a pull or merge request publishes the work. Leave it out; "
            + "the owner can open one from the Fleet window in the morning."

    public static func caller(_ identity: BridgeIdentity, store: Store) async throws -> Result<Caller, QueueRefusal> {
        guard identity.role == .workspace else { return .success(.owner) }
        guard let workspaceID = identity.workspaceID, let workspace = try await store.workspace(id: workspaceID) else {
            return .failure(QueueRefusal("This workspace is no longer in UplinkDev's database."))
        }
        guard workspace.isOrchestrator else { return .failure(QueueRefusal(workspaceRefusal)) }
        let authority = try await ChildPermissionCeiling.authority(of: identity, store: store)
        return .success(.orchestrator(workspaceID, project: workspace.repoID, authority: authority))
    }

    public static func task(
        from request: MCPRequest, as caller: Caller, projects: [Repo], presets: ModelPresetList, now: Date
    ) -> Result<QueuedTask, QueueRefusal> {
        guard let prompt = text(request.param("prompt")) else { return .failure(QueueRefusal("queue_add needs a prompt saying what the task is.")) }
        let project: Repo
        switch self.project(request, caller: caller, projects: projects) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let found): project = found
        }
        var launch = QueuedLaunch(preset: text(request.param("preset")), model: text(request.param("model")), effort: text(request.param("effort")))
        if let raw = text(request.param("agent")) {
            guard let agent = AgentKind(rawValue: raw), AgentKind.runnable.contains(agent) else {
                return .failure(QueueRefusal("UplinkDev cannot run '\(WorkspaceMessage.oneLine(raw))'. It runs "
                    + AgentKind.runnable.map(\.rawValue).joined(separator: ", ") + "."))
            }
            launch.agent = agent
        }
        if let raw = text(request.param("permission_mode")) {
            guard let mode = PermissionMode(rawValue: raw) else {
                return .failure(QueueRefusal("'\(WorkspaceMessage.oneLine(raw))' is not a permission mode. Use one of "
                    + PermissionMode.allCases.map(\.rawValue).joined(separator: ", ") + "."))
            }
            launch.permissionMode = mode
        }
        let choice: WorkspaceStartChoice
        switch launch.resolved(in: presets) {
        case .failure(let trouble): return .failure(QueueRefusal(trouble.sentence))
        case .success(let resolved): choice = resolved
        }
        var ceiling: PermissionMode?
        var addedBy: WorkspaceID?
        if case .orchestrator(let workspace, _, let authority) = caller {
            addedBy = workspace
            if request.param("open_pull_request")?.boolValue == true { return .failure(QueueRefusal(publishRefusal)) }
            if case .chat(let own) = authority {
                ceiling = own
                if let mode = choice.permissionMode,
                   let refusal = ChildPermissionCeiling.refusal(mode, on: choice.agent ?? .claudeCode, under: authority) {
                    return .failure(QueueRefusal(refusal))
                }
            }
        }
        var verification: QueuedVerification?
        if let verify = request.param("verify") {
            let command = text(verify) ?? text(verify["command"])
            guard let command else { return .failure(QueueRefusal("verify needs a command, such as 'make test'.")) }
            verification = QueuedVerification(
                command: command, timeoutSeconds: verify["timeout_seconds"]?.intValue ?? WorkspaceRun.defaultTimeout
            )
        }
        var review: QueuedReview?
        if let asked = request.param("review"), asked != .null, asked.boolValue != false {
            var agent: AgentKind?
            if let raw = text(asked["agent"]) {
                guard let found = AgentKind(rawValue: raw), AgentKind.runnable.contains(found) else {
                    return .failure(QueueRefusal("The reviewer's agent '\(WorkspaceMessage.oneLine(raw))' is not one UplinkDev runs."))
                }
                agent = found
            }
            review = QueuedReview(
                reviewer: ReviewerRequest(agent: agent, model: text(asked["model"]), effort: text(asked["effort"]), preset: text(asked["preset"])),
                maxRounds: asked["max_rounds"]?.intValue
            )
        }
        let dependsOn = (request.param("depends_on")?.arrayValue ?? []).compactMap(\.stringValue).map(QueuedTaskID.init)
        return .success(QueuedTask(
            projectID: project.id,
            prompt: prompt,
            launch: launch,
            baseBranch: text(request.param("base_branch")),
            dependsOn: dependsOn,
            verification: verification,
            maxRetries: request.param("max_retries")?.intValue ?? 0,
            review: review,
            openPullRequest: caller == .owner && request.param("open_pull_request")?.boolValue == true,
            addedBy: addedBy,
            permissionCeiling: ceiling,
            createdAt: now
        ))
    }

    static func project(_ request: MCPRequest, caller: Caller, projects: [Repo]) -> Result<Repo, QueueRefusal> {
        var reachable = projects
        var own: Repo?
        if case .orchestrator(_, let projectID, _) = caller {
            own = projects.first { $0.id == projectID }
            reachable = projects.filter { $0.profileID == own?.profileID }
        }
        guard let query = text(request.param("project")) else {
            guard let own else { return .failure(QueueRefusal("queue_add needs a project, by the name or the path project_list reports.")) }
            return .success(own)
        }
        let outcome = BridgeProjectLookup.find(query, in: reachable)
        if case .found(let repo) = outcome { return .success(repo) }
        return .failure(QueueRefusal(BridgeProjectLookup.refusal(for: query, outcome: outcome, projects: reachable) ?? "There is no such project."))
    }

    static func text(_ value: JSONValue?) -> String? {
        guard let raw = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    public static func json(_ task: QueuedTask, result: QueuedTaskResult?) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(task.id.rawValue),
            "title": .string(task.title),
            "state": .string(task.state.name),
            "state_line": .string(FleetBriefing.stateLine(task, result: result, now: Date())),
            "project": .string(task.projectID.rawValue),
            "depends_on": .array(task.dependsOn.map { .string($0.rawValue) }),
            "max_retries": .integer(task.maxRetries),
            "open_pull_request": .bool(task.openPullRequest),
        ]
        if let command = task.verification?.command { fields["verify"] = .string(command) }
        if let result {
            fields["workspace_id"] = result.workspaceID.map { .string($0.rawValue) } ?? .null
            fields["attempts"] = .integer(result.attempts.count)
            fields["verified"] = result.verifiedGreen.map(JSONValue.bool) ?? .null
            fields["cost_usd"] = .number(result.cost)
            fields["pull_request_url"] = result.pullRequestURL.map(JSONValue.string) ?? .null
            fields["notes"] = .array(result.notes.suffix(5).map(JSONValue.string))
        }
        return .object(fields)
    }
}
