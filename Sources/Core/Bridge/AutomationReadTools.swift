import Foundation

enum AutomationToolSupport {
    static let automationProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string("The automation, by the id or the name automation_list reports."),
    ])

    static func reachable(
        _ request: MCPRequest, as identity: BridgeIdentity, store: Store
    ) async throws -> Result<[Repo], BridgeProfileTrouble> {
        switch try await BridgeProfileReach.choice(request, allowsEvery: true, for: .talk, as: identity, store: store) {
        case .failure(let trouble): return .failure(trouble)
        case .success(let choice):
            let reached = choice.profiles
            guard !reached.isEmpty else { return .success(try await BridgeProfileScope.repos(for: identity, store: store)) }
            let every = try await store.repos()
            return .success(reached.flatMap { ProfileScope.repos(every, in: $0.id) })
        }
    }

    static func visible(
        _ request: MCPRequest, as identity: BridgeIdentity, store: Store
    ) async throws -> Result<([Automation], [Repo]), BridgeProfileTrouble> {
        switch try await reachable(request, as: identity, store: store) {
        case .failure(let trouble): return .failure(trouble)
        case .success(let projects):
            let ids = Set(projects.map(\.id))
            return .success((await AutomationStore.load(from: store).filter { ids.contains($0.projectID) }, projects))
        }
    }
}

public struct AutomationListTool: BridgeToolHandling {
    public static let name = "automation_list"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: AutomationListTool.name,
        description: """
            The owner's scheduled automations: each one's name, project, prompt, schedule in words, time \
            zone, whether it is switched on, when it runs next, when it last ran and how that went. An \
            automation adds a task to the overnight queue on its schedule. Only automations in the \
            caller's profile are listed, unless profile names another this connection can reach. Read \
            only; only the owner can create or change one.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([BridgeProfileReach.argument: BridgeProfileReach.listSchemaProperty]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        do {
            switch try await AutomationToolSupport.visible(request, as: identity, store: store) {
            case .failure(let trouble): return .failure(trouble.sentence)
            case .success(let (automations, projects)):
                let names = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let last = AutomationRunLog.latest(in: await AutomationRunLog.load(from: store))
                return .json(.object([
                    "automations": .array(automations.map {
                        AutomationOrder.json($0, project: names[$0.projectID], last: last[$0.id])
                    }),
                ]))
            }
        } catch {
            return .failure("UplinkDev could not read the automations: \(error.readableMessage)")
        }
    }
}

public struct AutomationRunsTool: BridgeToolHandling {
    public static let name = "automation_runs"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: AutomationRunsTool.name,
        description: """
            The run history of one automation, newest first: for each scheduled time, whether a task was \
            added to the overnight queue (with its id, for queue_list), skipped because the Mac was asleep \
            for longer than the grace, the automation was off or its project was gone, or failed with the \
            reason. At most the last 100 are kept. Read only.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "automation": AutomationToolSupport.automationProperty,
                BridgeProfileReach.argument: BridgeProfileReach.listSchemaProperty,
            ]),
            "required": .array([.string("automation")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let query = QueueOrder.text(request.param("automation")) else {
            return .failure("automation_runs needs the automation's id or name.")
        }
        do {
            switch try await AutomationToolSupport.visible(request, as: identity, store: store) {
            case .failure(let trouble): return .failure(trouble.sentence)
            case .success(let (automations, _)):
                switch AutomationStore.find(query, in: automations) {
                case .failure(let refusal): return .failure(refusal.sentence)
                case .success(let automation):
                    let runs = await AutomationRunLog.runs(of: automation.id, from: store)
                    return .json(.object([
                        "automation": .string(automation.id.rawValue),
                        "runs": .array(runs.reversed().map(AutomationOrder.json)),
                    ]))
                }
            }
        } catch {
            return .failure("UplinkDev could not read the automations: \(error.readableMessage)")
        }
    }
}
