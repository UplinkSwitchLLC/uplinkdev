import Foundation

enum AutomationEditSupport {
    static let ownerOnly =
        "Only the owner can create, change, delete or run an automation: it starts agents unattended on a schedule."

    static func string(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    static let fields: [String: JSONValue] = [
        "name": string("A short name, such as 'Morning triage'."),
        "project": string("The project, by the name or the path project_list reports."),
        "prompt": string("What the agent is asked to do each time, written for someone with no context beyond the project."),
        "schedule": string(
            "hourly :MM, daily HH:MM, weekdays HH:MM, weekly mon,fri HH:MM, or a five field cron expression "
                + "(minute hour day-of-month month day-of-week)."
        ),
        "time_zone": string("A time zone identifier, such as America/New_York. This Mac's own by default."),
        "preset": string("A saved preset's name."),
        "agent": string("One of " + AgentKind.runnable.map(\.rawValue).joined(separator: ", ") + "."),
        "model": .object(["type": .string("string")]),
        "effort": .object(["type": .string("string")]),
        "permission_mode": string(PermissionMode.allCases.map(\.rawValue).joined(separator: ", ")),
        "base_branch": string("The branch each run starts from. The project's default branch when left out."),
        "verify": string("The command that says a run is done, such as 'make test'."),
        "open_pull_request": .object(["type": .string("boolean"), "description": .string("Open a draft when a run is green.")]),
        "enabled": .object(["type": .string("boolean")]),
        "grace_minutes": .object([
            "type": .string("integer"),
            "description": .string("How late a run may still start after the Mac was asleep. 720 by default."),
        ]),
    ]

    static func context(_ store: Store) async throws -> ([Repo], ModelPresetList) {
        (try await store.repos(), await ModelPresetList.load(from: store))
    }

    static func answer(_ automation: Automation, store: Store) async -> BridgeToolResult {
        let project = try? await store.repo(id: automation.projectID)
        return .json(AutomationOrder.json(automation, project: project, last: nil))
    }
}

public struct AutomationCreateTool: BridgeToolHandling {
    public static let name = "automation_create"

    public init() {}

    public let roles: Set<BridgeRole> = [.owner]

    public let tool = BridgeTool(
        name: AutomationCreateTool.name,
        description: """
            Owner only. Schedule an agent: on each scheduled time UplinkDev adds a task to the overnight \
            queue, which starts it in a new workspace, runs the verify command, retries, reviews and \
            reports it in the Fleet window. A run that was due while the Mac slept still starts on waking \
            when it is less than grace_minutes late, and is recorded as missed otherwise.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(AutomationEditSupport.fields),
            "required": .array([.string("name"), .string("project"), .string("prompt"), .string("schedule")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard identity.role == .owner else { return .failure(AutomationEditSupport.ownerOnly) }
        do {
            let (projects, presets) = try await AutomationEditSupport.context(store)
            switch AutomationOrder.create(from: request, projects: projects, presets: presets, now: Date()) {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let automation):
                try await AutomationStore.change(in: store) { list in list.append(automation) }
                return await AutomationEditSupport.answer(automation, store: store)
            }
        } catch {
            return .failure("UplinkDev could not save the automation: \(error.readableMessage)")
        }
    }
}

public struct AutomationUpdateTool: BridgeToolHandling {
    public static let name = "automation_update"

    public init() {}

    public let roles: Set<BridgeRole> = [.owner]

    public let tool = BridgeTool(
        name: AutomationUpdateTool.name,
        description: """
            Owner only. Change an automation: any field automation_create takes, and enabled to switch it \
            on or off. A new schedule or time zone moves its next run.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(AutomationEditSupport.fields.merging(["automation": AutomationToolSupport.automationProperty]) { first, _ in first }),
            "required": .array([.string("automation")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard identity.role == .owner else { return .failure(AutomationEditSupport.ownerOnly) }
        guard let query = QueueOrder.text(request.param("automation")) else {
            return .failure("automation_update needs the automation's id or name.")
        }
        do {
            let (projects, presets) = try await AutomationEditSupport.context(store)
            let now = Date()
            let changed = try await AutomationStore.change(in: store) { list -> Result<Automation, AutomationRefusal> in
                switch AutomationStore.find(query, in: list) {
                case .failure(let refusal): return .failure(refusal)
                case .success(let found):
                    let edited = AutomationOrder.edit(found, from: request, projects: projects, presets: presets, now: now)
                    if case .success(let automation) = edited, let index = list.firstIndex(where: { $0.id == found.id }) {
                        list[index] = automation
                    }
                    return edited
                }
            }
            switch changed {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let automation): return await AutomationEditSupport.answer(automation, store: store)
            }
        } catch {
            return .failure("UplinkDev could not save the automation: \(error.readableMessage)")
        }
    }
}

public struct AutomationDeleteTool: BridgeToolHandling {
    public static let name = "automation_delete"

    public init() {}

    public let roles: Set<BridgeRole> = [.owner]

    public let tool = BridgeTool(
        name: AutomationDeleteTool.name,
        description: """
            Owner only. Delete an automation and its run history. Tasks it already added to the queue are \
            left where they are.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(["automation": AutomationToolSupport.automationProperty]),
            "required": .array([.string("automation")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard identity.role == .owner else { return .failure(AutomationEditSupport.ownerOnly) }
        guard let query = QueueOrder.text(request.param("automation")) else {
            return .failure("automation_delete needs the automation's id or name.")
        }
        do {
            let removed = try await AutomationStore.change(in: store) { list -> Result<Automation, AutomationRefusal> in
                let found = AutomationStore.find(query, in: list)
                if case .success(let automation) = found { list.removeAll { $0.id == automation.id } }
                return found
            }
            switch removed {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let automation):
                await AutomationRunLog.forget(automation.id, in: store)
                return .json(.object(["deleted": .string(automation.id.rawValue), "name": .string(automation.name)]))
            }
        } catch {
            return .failure("UplinkDev could not save the automations: \(error.readableMessage)")
        }
    }
}

public struct AutomationRunNowTool: BridgeToolHandling {
    public static let name = "automation_run_now"

    private let keeper: AutomationKeeperReaching

    public init(keeper: @escaping AutomationKeeperReaching) {
        self.keeper = keeper
    }

    public let roles: Set<BridgeRole> = [.owner]

    public let tool = BridgeTool(
        name: AutomationRunNowTool.name,
        description: """
            Owner only. Run an automation now, outside its schedule: its task is added to the overnight \
            queue and starts as soon as a slot is free, even outside the queue's hours. Its next \
            scheduled run is unchanged.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(["automation": AutomationToolSupport.automationProperty]),
            "required": .array([.string("automation")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard identity.role == .owner else { return .failure(AutomationEditSupport.ownerOnly) }
        guard let query = QueueOrder.text(request.param("automation")) else {
            return .failure("automation_run_now needs the automation's id or name.")
        }
        let automation: Automation
        switch AutomationStore.find(query, in: await AutomationStore.load(from: store)) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let found): automation = found
        }
        guard let keeper = await keeper() else { return .failure(AutomationKeeper.notReady) }
        switch await keeper.runNow(automation.id) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let run): return .json(AutomationOrder.json(run))
        }
    }
}
