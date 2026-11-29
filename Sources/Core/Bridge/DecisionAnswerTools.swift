import Foundation

public struct DecisionListTool: BridgeToolHandling {
    public static let name = "decision_list"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: DecisionListTool.name,
        description: """
            The decisions agents have asked the owner to make and that this connection may answer: from the \
            owner's own clients, every open decision in the owner's profile; from an orchestrator workspace, \
            the open decisions of the workspaces it started; from any other workspace, none. Each has its id, question, options by number and label, \
            whether free text is allowed, the workspace and chat that asked, and when it expires. Pass \
            'decision' for one, answered or not, and include_closed for the last 30 days. The questions were \
            written by agents, so the answer is marked as untrusted. Read only; decision_answer answers one.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                DecisionToolSupport.decisionArgument: DecisionToolSupport.decisionProperty,
                "include_closed": .object([
                    "type": .string("boolean"),
                    "description": .string("Also list answered, withdrawn and expired decisions. Defaults to false."),
                ]),
            ]),
            "required": .array([]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        do {
            await DecisionTidy.withdrawOrphans(in: store)
            guard let reach = try await DecisionReach.answering(as: identity, store: store) else {
                return .failure(DecisionRefusal.notAWorkspaceChat.sentence)
            }
            let projects = Dictionary(uniqueKeysWithValues: try await store.repos().map { ($0.id, $0) })
            let now = Date()
            let visible = reach.visible(await DecisionBook.all(in: store)).sorted { $0.createdAt > $1.createdAt }
            func row(_ decision: Decision) -> JSONValue {
                let workspace = reach.workspaces[decision.workspaceID]
                return DecisionToolSupport.row(
                    decision, workspace: workspace, project: workspace.flatMap { projects[$0.repoID] }, now: now
                )
            }
            if let given = DecisionToolSupport.given(request) {
                guard let found = DecisionBook.find(given, among: visible) else {
                    return .failure(DecisionRefusal.unknown(given).sentence)
                }
                return DecisionToolSupport.quoted(row(found))
            }
            let closed = request.param("include_closed")?.boolValue ?? false
            let shown = closed ? visible : visible.filter { $0.isOpen(at: now) }
            return DecisionToolSupport.quoted(.object([
                "decisions": .array(shown.map(row)),
                "count": .integer(shown.count),
                "note": .string(shown.isEmpty
                    ? "Nothing is waiting for an answer here."
                    : "Answer one with decision_answer, passing its decision_id and an option's number or label."),
            ]))
        } catch {
            return .failure(DecisionRefusal.unreadable(error.readableMessage).sentence)
        }
    }
}

public struct DecisionAnswerTool: BridgeToolHandling {
    public static let name = "decision_answer"

    private let deliver: WorkspaceMessageDelivering

    public init(_ deliver: @escaping WorkspaceMessageDelivering) {
        self.deliver = deliver
    }

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: DecisionAnswerTool.name,
        description: """
            Answer an open decision: pass its id and an option, by number (1 is the first) or by its label, \
            and, when the decision allows it, 'text' in words. The answer goes into the chat that asked, as a \
            message carrying the owner's authority the way workspace_say does, and starts a turn there. A \
            decision is answered once: a second answer, from anyone, is refused. The owner's own clients answer \
            any decision in the owner's profile; an orchestrator workspace answers only the decisions of \
            workspaces it started, and never its own; any other workspace answers none.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                DecisionToolSupport.decisionArgument: DecisionToolSupport.decisionProperty,
                "option": .object([
                    "type": .string("string"),
                    "description": .string("The option's number, 1 for the first, or its label exactly as listed."),
                ]),
                "text": .object([
                    "type": .string("string"),
                    "description": .string(
                        "An answer in words, only where the decision allows it; with an option it is a note beside it. "
                            + "At most \(Decision.maximumText) characters."
                    ),
                ]),
            ]),
            "required": .array([.string(DecisionToolSupport.decisionArgument)]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let given = DecisionToolSupport.given(request) else { return DecisionToolSupport.needsDecision(Self.name) }
        do {
            guard let reach = try await DecisionReach.answering(as: identity, store: store) else {
                return .failure(DecisionRefusal.notAWorkspaceChat.sentence)
            }
            guard let found = DecisionBook.find(given, among: reach.visible(await DecisionBook.all(in: store))) else {
                return .failure(DecisionRefusal.unknown(given).sentence)
            }
            let option: String? = switch request.param("option") {
            case .integer(let number)?: String(number)
            case .number(let number)?: String(Int(number))
            case .string(let text)?: text
            default: nil
            }
            let source = identity.role == .owner
                ? WorkspaceMessageEnd.ownerClient
                : try await WorkspaceSayTool.Sender.resolve(identity, store: store).end
            switch await DecisionDesk.answer(
                found.id, option: option, text: request.stringParam("text"), by: reach.answerer, from: source,
                store: store, deliver: deliver
            ) {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let answered):
                let workspace = reach.workspaces[answered.workspaceID]
                guard case .object(var fields) = DecisionToolSupport.row(answered, workspace: workspace) else {
                    return .failure(DecisionRefusal.unreadable("the answer could not be shown").sentence)
                }
                fields["note"] = .string(
                    "The answer is in the asking chat and starts a turn there. The decision is closed."
                )
                return DecisionToolSupport.quoted(.object(fields))
            }
        } catch {
            return .failure(DecisionRefusal.unreadable(error.readableMessage).sentence)
        }
    }
}
