import Foundation

public typealias ReviewPassReaching = @Sendable () async -> ReviewPass?

enum ReviewToolSupport {
    static let notReady = "UplinkDev's review pass is not running yet. Try again in a moment."

    static let reviewArgument: JSONValue = .object([
        "type": .string("string"),
        "description": .string("The review loop id review_start answered with."),
    ])

    static func readable(_ record: ReviewLoopRecord, by identity: BridgeIdentity) -> Bool {
        guard let caller = identity.workspaceID else { return identity.role == .owner }
        return caller == record.coordinator.workspaceID || caller == record.worker.workspaceID
    }

    static func stoppable(_ record: ReviewLoopRecord, by identity: BridgeIdentity) -> Bool {
        guard let caller = identity.workspaceID else { return identity.role == .owner }
        return caller == record.coordinator.workspaceID
    }

    static func unknown(_ given: String) -> String {
        "There is no review loop '\(WorkspaceMessage.oneLine(given))' that this connection started."
    }

    static func answer(_ record: ReviewLoopRecord, store: Store) async -> JSONValue {
        var worker: Session?
        if let chat = record.worker.sessionID { worker = try? await store.session(id: chat) }
        var reviewer: Session?
        if let chat = record.reviewer.sessionID { reviewer = try? await store.session(id: chat) }
        return ReviewLoopSummary.json(record, workerCost: worker?.costUSD, reviewerCost: reviewer?.costUSD)
    }
}

public struct ReviewStartTool: BridgeToolHandling {
    public static let name = "review_start"

    private let pass: ReviewPassReaching

    public init(pass: @escaping ReviewPassReaching) {
        self.pass = pass
    }

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: ReviewStartTool.name,
        description: """
            Start a cross-model review loop on a worker's diff. UplinkDev starts a reviewer as a new \
            workspace cut at the worker's last commit, in plan mode where its agent has one, and sends \
            it the worker's whole diff (committed and uncommitted), the task the worker was given and \
            any 'focus'. The reviewer answers with file and line findings in a fixed JSON shape. \
            Findings go back to the worker's chat as review comments on those lines, exactly like the \
            owner's own; when the worker's turn ends the same reviewer chat reviews the new diff. It \
            repeats until a round is clean (a round of nothing but nits counts as clean unless \
            'nits_count' is set) or 'max_rounds' is reached (default from settings, normally 3, at \
            most 10). Then this chat is told once, with any open findings, and the reviewer \
            workspace is archived.

            'workspace' is the worker: one you started, or your own. Leave it out for your own. The \
            reviewer must differ from the worker in agent or model, so name 'reviewer' with an \
            'agent', a 'model' or a saved 'preset'; leave fields out to take them from this chat. \
            Pass allow_same_model only when you mean a second look from the same model.

            It answers at once with the loop id; follow it with review_status. It costs real money: \
            each round is a reviewer turn and a worker turn, and the reviewer workspace counts \
            against how many workspaces you may start. A workspace that was itself started by an \
            agent cannot start a review.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "workspace": .object([
                    "type": .string("string"),
                    "description": .string(
                        "The worker's workspace, by the id workspace_start or workspace_list reports. Leave "
                            + "it out for your own. Required from a client that is not in a workspace."
                    ),
                ]),
                "reviewer": .object([
                    "type": .string("object"),
                    "description": .string("Who reviews: any of agent, model, effort and preset."),
                    "properties": .object([
                        "agent": .object([
                            "type": .string("string"),
                            "enum": .array(AgentKind.runnable.map { .string($0.rawValue) }),
                        ]),
                        "model": .object(["type": .string("string")]),
                        "effort": .object(["type": .string("string")]),
                        "preset": .object(["type": .string("string")]),
                    ]),
                ]),
                "max_rounds": .object([
                    "type": .string("integer"),
                    "description": .string("At most this many review rounds, 1 to \(ReviewLoop.maximumRounds)."),
                ]),
                "focus": .object([
                    "type": .string("string"),
                    "description": .string("What the reviewer should look at most closely, added to its prompt."),
                ]),
                "allow_same_model": .object([
                    "type": .string("boolean"),
                    "description": .string("Allow a reviewer on the same agent and model as the worker."),
                ]),
                "nits_count": .object([
                    "type": .string("boolean"),
                    "description": .string("Send nits back to the worker too, instead of counting a nits-only round as clean."),
                ]),
            ]),
            "required": .array([]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        do {
            let target: BridgeReadTarget
            switch try await BridgeReadTarget.resolve(request, as: identity, store: store) {
            case .failure(let trouble): return .failure(trouble.sentence(tool: Self.name))
            case .success(let found): target = found
            }
            guard target.profile == nil else { return .failure("review_start does not reach into another profile.") }
            guard let caller = try await WorkspaceChildAuthority.caller(of: identity, store: store) else {
                return .failure("This workspace is no longer in UplinkDev's database.")
            }
            if let own = identity.workspaceID, try await store.workspace(id: own)?.origin.isAgentSpawned == true {
                return .failure(
                    "This workspace was itself started by an agent, and those cannot start a reviewer. "
                        + "Report back and let the workspace that started you ask for the review."
                )
            }
            if case .refused(let sentence) = WorkspaceChildAuthority.decide(.review, by: caller, on: target.workspace) {
                return .failure(sentence)
            }
            let reviewer: ReviewerRequest
            switch Self.reviewer(request.param("reviewer")) {
            case .failure(let refusal): return .failure(refusal.reason)
            case .success(let read): reviewer = read
            }
            guard let pass = await pass() else { return .failure(ReviewToolSupport.notReady) }
            let order = ReviewOrder(
                worker: target.workspace, reviewer: reviewer, rounds: request.param("max_rounds")?.intValue,
                focus: AgentStartTool.text(request.stringParam("focus") ?? ""),
                allowsSameModel: request.param("allow_same_model")?.boolValue ?? false,
                nitsCount: request.param("nits_count")?.boolValue ?? false
            )
            switch await pass.begin(order, as: identity) {
            case .failure(let refusal): return .failure(refusal.reason)
            case .success(let record):
                return .json(await ReviewToolSupport.answer(record, store: store))
            }
        } catch {
            return .failure("UplinkDev could not start the review: \(error.readableMessage)")
        }
    }

    static func reviewer(_ value: JSONValue?) -> Result<ReviewerRequest, ReviewRefusal> {
        guard let value, value != .null else { return .success(ReviewerRequest()) }
        guard case .object(let fields) = value else {
            return .failure(ReviewRefusal("'reviewer' is an object with any of agent, model, effort and preset."))
        }
        let text: (String) -> String? = { fields[$0]?.stringValue.flatMap(AgentStartTool.text) }
        var agent: AgentKind?
        if let raw = text("agent") {
            guard let kind = AgentKind(rawValue: raw), kind.canRunWorkspaces else {
                return .failure(ReviewRefusal(
                    "UplinkDev cannot run '\(WorkspaceMessage.oneLine(raw))'. It runs "
                        + AgentKind.runnable.map(\.rawValue).joined(separator: ", ") + "."
                ))
            }
            agent = kind
        }
        return .success(ReviewerRequest(agent: agent, model: text("model"), effort: text("effort"), preset: text("preset")))
    }
}

public struct ReviewStatusTool: BridgeToolHandling {
    public static let name = "review_status"

    private let pass: ReviewPassReaching

    public init(pass: @escaping ReviewPassReaching) {
        self.pass = pass
    }

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: ReviewStatusTool.name,
        description: """
            Where a review loop started with review_start stands: its state (waiting_for_worker, \
            waiting_for_reviewer, clean or stopped, with why), the round and the cap, the worker and \
            the reviewer with what each has cost since the loop began, the last round's findings as \
            structured JSON, findings the reviewer gave that were set aside because they named a \
            file or line outside the diff, and whether the reviewer workspace has been archived. \
            Served to the chat that started the loop, to the worker's workspace and to the owner. \
            It reads and changes nothing.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(["review": ReviewToolSupport.reviewArgument]),
            "required": .array([.string("review")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let given = request.stringParam("review").flatMap(AgentStartTool.text) else {
            return .failure("review_status needs the review loop id.")
        }
        guard let pass = await pass() else { return .failure(ReviewToolSupport.notReady) }
        guard let record = await pass.record(ReviewLoopID(given)), ReviewToolSupport.readable(record, by: identity) else {
            return .failure(ReviewToolSupport.unknown(given))
        }
        return .json(await ReviewToolSupport.answer(record, store: store))
    }
}

public struct ReviewStopTool: BridgeToolHandling {
    public static let name = "review_stop"

    private let pass: ReviewPassReaching

    public init(pass: @escaping ReviewPassReaching) {
        self.pass = pass
    }

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: ReviewStopTool.name,
        description: """
            Stop a review loop you started. Nothing more is sent to the worker or the reviewer, the \
            chat that started it is told the loop stopped, and the reviewer workspace is archived \
            through the normal safety checks once its agent is at rest. A turn either agent is \
            already running is not interrupted, and no work is undone.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object(["review": ReviewToolSupport.reviewArgument]),
            "required": .array([.string("review")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let given = request.stringParam("review").flatMap(AgentStartTool.text) else {
            return .failure("review_stop needs the review loop id.")
        }
        guard let pass = await pass() else { return .failure(ReviewToolSupport.notReady) }
        guard let record = await pass.record(ReviewLoopID(given)), ReviewToolSupport.stoppable(record, by: identity) else {
            return .failure(ReviewToolSupport.unknown(given))
        }
        guard let stopped = await pass.stop(record.id) else { return .failure(ReviewToolSupport.unknown(given)) }
        return .json(await ReviewToolSupport.answer(stopped, store: store))
    }
}
