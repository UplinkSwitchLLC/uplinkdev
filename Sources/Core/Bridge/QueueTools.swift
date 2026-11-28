import Foundation

public typealias QueueRunnerReaching = @Sendable () async -> QueueRunner?

enum QueueToolSupport {
    static let notReady = "UplinkDev's overnight queue is not running yet. Try again in a moment."

    static func visible(_ task: QueuedTask, to identity: BridgeIdentity) -> Bool {
        guard identity.role == .workspace else { return true }
        return task.addedBy != nil && task.addedBy == identity.workspaceID
    }
}

public struct QueueAddTool: BridgeToolHandling {
    public static let name = "queue_add"

    private let runner: QueueRunnerReaching

    public init(runner: @escaping QueueRunnerReaching) {
        self.runner = runner
    }

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: QueueAddTool.name,
        description: """
            Add a task to UplinkDev's overnight queue. The queue starts it in a new workspace when its \
            dependencies have finished green and a slot is free, waits for the agent's turn, runs the \
            'verify' command in the worktree, sends a failing output back to the same chat up to \
            'max_retries' times, optionally has another model review it, and verifies again. It runs \
            unattended: it never answers a permission ask or a question, and never widens a permission \
            mode. Name the harness with 'preset', or with 'agent', 'model', 'effort' and \
            'permission_mode'. 'depends_on' lists ids queue_add or queue_list answered with; a cycle is \
            refused. From a workspace only a project's orchestrator may call it, a task it adds may not \
            run with more permission than it has, and 'open_pull_request' is the owner's alone.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "project": .object(["type": .string("string"), "description": .string("The project, by name or path. Inside a workspace, leave it out for your own.")]),
                "prompt": .object(["type": .string("string"), "description": .string("The task, written for someone with no context beyond the project.")]),
                "preset": .object(["type": .string("string"), "description": .string("A saved preset's name.")]),
                "agent": .object(["type": .string("string"), "description": .string("One of " + AgentKind.runnable.map(\.rawValue).joined(separator: ", ") + ".")]),
                "model": .object(["type": .string("string")]),
                "effort": .object(["type": .string("string")]),
                "permission_mode": .object(["type": .string("string"), "description": .string(ChildPermissionCeiling.description)]),
                "base_branch": .object(["type": .string("string")]),
                "depends_on": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "verify": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "command": .object(["type": .string("string")]),
                        "timeout_seconds": .object(["type": .string("integer")]),
                    ]),
                    "description": .string("The command that says the task is done, such as 'make test'."),
                ]),
                "max_retries": .object(["type": .string("integer"), "description": .string("0 to 5.")]),
                "review": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "agent": .object(["type": .string("string")]),
                        "model": .object(["type": .string("string")]),
                        "effort": .object(["type": .string("string")]),
                        "preset": .object(["type": .string("string")]),
                        "max_rounds": .object(["type": .string("integer")]),
                    ]),
                ]),
                "open_pull_request": .object(["type": .string("boolean"), "description": .string("Owner only: open a draft when it is green.")]),
            ]),
            "required": .array([.string("prompt")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        do {
            let caller: QueueOrder.Caller
            switch try await QueueOrder.caller(identity, store: store) {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let found): caller = found
            }
            let made = QueueOrder.task(
                from: request, as: caller, projects: try await store.repos(),
                presets: await ModelPresetList.load(from: store), now: Date()
            )
            let task: QueuedTask
            switch made {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let built): task = built
            }
            guard let runner = await runner() else { return .failure(QueueToolSupport.notReady) }
            switch await runner.add(task) {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let added): return .json(QueueOrder.json(added, result: nil))
            }
        } catch {
            return .failure("UplinkDev could not read who is asking: \(error.readableMessage)")
        }
    }
}

public struct QueueListTool: BridgeToolHandling {
    public static let name = "queue_list"

    private let runner: QueueRunnerReaching

    public init(runner: @escaping QueueRunnerReaching) {
        self.runner = runner
    }

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: QueueListTool.name,
        description: """
            List the overnight queue's tasks with their state, attempts, verification result, cost and \
            pull request. From a workspace, only the tasks it added are listed.
            """,
        inputSchema: .object(["type": .string("object"), "properties": .object([:]), "additionalProperties": .bool(false)])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let runner = await runner() else { return .failure(QueueToolSupport.notReady) }
        let snapshot = await runner.snapshot()
        let tasks = snapshot.queue.tasks.filter { QueueToolSupport.visible($0, to: identity) }
        var answer: [String: JSONValue] = [
            "tasks": .array(tasks.map { QueueOrder.json($0, result: snapshot.results[$0.id]) }),
        ]
        answer["halt"] = snapshot.halt.map { .string(FleetBriefing.haltSentence($0)) } ?? .null
        return .json(.object(answer))
    }
}

public struct QueueCancelTool: BridgeToolHandling {
    public static let name = "queue_cancel"

    private let runner: QueueRunnerReaching

    public init(runner: @escaping QueueRunnerReaching) {
        self.runner = runner
    }

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: QueueCancelTool.name,
        description: """
            Cancel a task in the overnight queue. A running agent is stopped, its workspace is kept, and \
            tasks that depend on it are blocked. From a workspace, only a task it added may be cancelled.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(["task": .object(["type": .string("string"), "description": .string("The task id.")])]),
            "required": .array([.string("task")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let raw = request.stringParam("task") else { return .failure("queue_cancel needs the task's id.") }
        guard let runner = await runner() else { return .failure(QueueToolSupport.notReady) }
        let id = QueuedTaskID(raw)
        guard let task = await runner.snapshot().queue.task(id), QueueToolSupport.visible(task, to: identity) else {
            return .failure(TaskQueueRefusal.unknownTask(id).sentence)
        }
        switch await runner.cancel(id) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let cancelled): return .json(QueueOrder.json(cancelled, result: nil))
        }
    }
}
