import Foundation

public enum AutomationOrder {
    static let text = QueueOrder.text

    public static func create(
        from request: MCPRequest, projects: [Repo], presets: ModelPresetList, now: Date
    ) -> Result<Automation, AutomationRefusal> {
        guard let name = text(request.param("name")) else {
            return .failure(AutomationRefusal("automation_create needs a name, such as 'Nightly dependency bump'."))
        }
        guard let prompt = text(request.param("prompt")) else {
            return .failure(AutomationRefusal("automation_create needs a prompt saying what the agent does each time."))
        }
        guard let query = text(request.param("project")) else {
            return .failure(AutomationRefusal("automation_create needs a project, by the name or the path project_list reports."))
        }
        let project: Repo
        switch self.project(query, in: projects) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let found): project = found
        }
        guard let rawSchedule = text(request.param("schedule")) else {
            return .failure(AutomationRefusal(AutomationScheduleTrouble.empty.sentence))
        }
        let automation = Automation(
            name: name, projectID: project.id, prompt: prompt,
            schedule: .hourly(minute: 0), timeZone: TimeZone.current.identifier, createdAt: now
        )
        var fields = request.params?.objectValue ?? [:]
        fields["schedule"] = .string(rawSchedule)
        fields["name"] = nil
        fields["prompt"] = nil
        fields["project"] = nil
        return apply(fields, to: automation, projects: projects, presets: presets, now: now).map { created in
            var fresh = created
            fresh.reschedule(after: now)
            return fresh
        }
    }

    public static func edit(
        _ automation: Automation, from request: MCPRequest, projects: [Repo], presets: ModelPresetList, now: Date
    ) -> Result<Automation, AutomationRefusal> {
        var fields = request.params?.objectValue ?? [:]
        fields["automation"] = nil
        guard !fields.isEmpty else {
            return .failure(AutomationRefusal("automation_update was given nothing to change. Name a field, such as enabled or schedule."))
        }
        return apply(fields, to: automation, projects: projects, presets: presets, now: now)
    }

    static func apply(
        _ fields: [String: JSONValue], to original: Automation, projects: [Repo], presets: ModelPresetList, now: Date
    ) -> Result<Automation, AutomationRefusal> {
        var automation = original
        if fields["name"] != nil {
            guard let name = text(fields["name"]) else { return .failure(AutomationRefusal("An automation's name cannot be empty.")) }
            automation.name = name
        }
        if fields["prompt"] != nil {
            guard let prompt = text(fields["prompt"]) else { return .failure(AutomationRefusal("An automation's prompt cannot be empty.")) }
            automation.prompt = prompt
        }
        if let query = text(fields["project"]) {
            switch project(query, in: projects) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let found): automation.projectID = found.id
            }
        }
        if let raw = text(fields["schedule"]) {
            switch AutomationSchedule.parse(raw) {
            case .failure(let trouble): return .failure(AutomationRefusal(trouble.sentence))
            case .success(let schedule): automation.schedule = schedule
            }
        }
        if let zone = text(fields["time_zone"]) {
            guard TimeZone(identifier: zone) != nil else {
                return .failure(AutomationRefusal(AutomationScheduleTrouble.unknownTimeZone(zone).sentence))
            }
            automation.timeZone = zone
        }
        if fields["schedule"] != nil || fields["time_zone"] != nil,
           automation.schedule.next(after: now, in: automation.zone) == nil {
            return .failure(AutomationRefusal(AutomationScheduleTrouble.noDateInEightYears.sentence))
        }
        switch launch(fields, onto: automation.launch, presets: presets) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let launch): automation.launch = launch
        }
        if fields["base_branch"] != nil { automation.baseBranch = text(fields["base_branch"]) }
        if fields["verify"] != nil { automation.verifyCommand = text(fields["verify"]) }
        if let open = fields["open_pull_request"]?.boolValue { automation.openPullRequest = open }
        if let enabled = fields["enabled"]?.boolValue { automation.enabled = enabled }
        if let grace = fields["grace_minutes"]?.intValue { automation.graceMinutes = Automation.cap(grace: grace) }
        let timing = automation.schedule != original.schedule || automation.timeZone != original.timeZone
            || (automation.enabled && !original.enabled)
        if timing || automation.nextRunAt == nil { automation.reschedule(after: now) }
        return .success(automation)
    }

    static func launch(_ fields: [String: JSONValue], onto start: QueuedLaunch, presets: ModelPresetList) -> Result<QueuedLaunch, AutomationRefusal> {
        var launch = start
        if fields["preset"] != nil { launch.preset = text(fields["preset"]) }
        if fields["model"] != nil { launch.model = text(fields["model"]) }
        if fields["effort"] != nil { launch.effort = text(fields["effort"]) }
        if fields["agent"] != nil {
            if let raw = text(fields["agent"]) {
                guard let agent = AgentKind(rawValue: raw), AgentKind.runnable.contains(agent) else {
                    return .failure(AutomationRefusal("UplinkDev cannot run '\(WorkspaceMessage.oneLine(raw))'. It runs "
                        + AgentKind.runnable.map(\.rawValue).joined(separator: ", ") + "."))
                }
                launch.agent = agent
            } else {
                launch.agent = nil
            }
        }
        if fields["permission_mode"] != nil {
            if let raw = text(fields["permission_mode"]) {
                guard let mode = PermissionMode(rawValue: raw) else {
                    return .failure(AutomationRefusal("'\(WorkspaceMessage.oneLine(raw))' is not a permission mode. Use one of "
                        + PermissionMode.allCases.map(\.rawValue).joined(separator: ", ") + "."))
                }
                launch.permissionMode = mode
            } else {
                launch.permissionMode = nil
            }
        }
        if case .failure(let trouble) = launch.resolved(in: presets) { return .failure(AutomationRefusal(trouble.sentence)) }
        return .success(launch)
    }

    static func project(_ query: String, in projects: [Repo]) -> Result<Repo, AutomationRefusal> {
        let outcome = BridgeProjectLookup.find(query, in: projects)
        if case .found(let repo) = outcome { return .success(repo) }
        return .failure(AutomationRefusal(
            BridgeProjectLookup.refusal(for: query, outcome: outcome, projects: projects) ?? "There is no such project."
        ))
    }

    public static func json(_ automation: Automation, project: Repo?, last: AutomationRun?) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(automation.id.rawValue),
            "name": .string(automation.name),
            "project": .string(automation.projectID.rawValue),
            "project_name": project.map { .string($0.name) } ?? .null,
            "prompt": .string(automation.prompt),
            "schedule": .string(automation.schedule.text),
            "schedule_line": .string(automation.scheduleLine),
            "time_zone": .string(automation.timeZone),
            "enabled": .bool(automation.enabled),
            "grace_minutes": .integer(automation.graceMinutes),
            "open_pull_request": .bool(automation.openPullRequest),
            "next_run_at": automation.nextRunAt.map { .string(stamp($0)) } ?? .null,
            "last_run_at": automation.lastRunAt.map { .string(stamp($0)) } ?? .null,
            "last_outcome": last.map { .string($0.outcome.sentence) } ?? .null,
        ]
        fields["verify"] = automation.verifyCommand.map(JSONValue.string) ?? .null
        fields["base_branch"] = automation.baseBranch.map(JSONValue.string) ?? .null
        fields["preset"] = automation.launch.preset.map(JSONValue.string) ?? .null
        fields["agent"] = automation.launch.agent.map { .string($0.rawValue) } ?? .null
        fields["model"] = automation.launch.model.map(JSONValue.string) ?? .null
        fields["effort"] = automation.launch.effort.map(JSONValue.string) ?? .null
        fields["permission_mode"] = automation.launch.permissionMode.map { .string($0.rawValue) } ?? .null
        return .object(fields)
    }

    public static func json(_ run: AutomationRun) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(run.id.rawValue),
            "automation": .string(run.automationID.rawValue),
            "occurrence": .string(stamp(run.occurrence)),
            "decided_at": .string(stamp(run.decidedAt)),
            "outcome": .string(run.outcome.name),
            "sentence": .string(run.outcome.sentence),
        ]
        if case .queued(let task) = run.outcome { fields["task"] = .string(task.rawValue) }
        return .object(fields)
    }

    static func stamp(_ date: Date) -> String {
        date.formatted(.iso8601)
    }
}
