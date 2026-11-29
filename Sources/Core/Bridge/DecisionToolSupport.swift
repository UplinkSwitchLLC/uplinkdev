import Foundation

enum DecisionToolSupport {
    static let decisionArgument = "decision"

    static let decisionProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string("The decision's id, as decision_ask or decision_list reported it, or its first six characters or more."),
    ])

    static func given(_ request: MCPRequest) -> String? {
        AgentStartTool.text(request.stringParam(decisionArgument))
    }

    static func needsDecision(_ tool: String) -> BridgeToolResult {
        .failure("\(tool) needs '\(decisionArgument)': the id decision_ask or decision_list reported.")
    }

    static func row(
        _ decision: Decision, workspace: Workspace? = nil, project: Repo? = nil, now: Date = Date()
    ) -> JSONValue {
        let state = decision.isOpen && decision.hasExpired(at: now) ? "expired" : decision.state.word
        var fields: [String: JSONValue] = [
            "decision_id": .string(decision.id.rawValue),
            "state": .string(state),
            "question": .string(decision.question),
            "detail": decision.detail.map(JSONValue.string) ?? .null,
            "options": .array(decision.options.enumerated().map { index, option in
                .object([
                    "number": .integer(index + 1),
                    "label": .string(option.label),
                    "description": option.description.map(JSONValue.string) ?? .null,
                ])
            }),
            "allows_text": .bool(decision.allowsText),
            "workspace_id": .string(decision.workspaceID.rawValue),
            "chat_id": .string(decision.sessionID.rawValue),
            "created_at": .string(decision.createdAt.formatted(.iso8601)),
            "expires_at": decision.expiresAt.map { .string($0.formatted(.iso8601)) } ?? .null,
            "closed_at": decision.state.closedAt.map { .string($0.formatted(.iso8601)) } ?? .null,
            "delivered": .bool(decision.delivery?.deliveredAt != nil),
            "answer": answer(decision),
        ]
        if let workspace { fields["workspace"] = .string(workspace.name) }
        if let project { fields["project"] = .string(project.name) }
        return .object(fields)
    }

    static func answer(_ decision: Decision) -> JSONValue {
        guard let answer = decision.answer else { return .null }
        var fields: [String: JSONValue] = [
            "by": .string(answer.by.word),
            "at": .string(answer.at.formatted(.iso8601)),
            "text": answer.text.map(JSONValue.string) ?? .null,
            "option_number": answer.option.map { .integer($0 + 1) } ?? .null,
            "option_label": decision.chosen.map { .string($0.label) } ?? .null,
        ]
        if case .lead(let id) = answer.by { fields["lead_workspace_id"] = .string(id.rawValue) }
        return .object(fields)
    }

    static func quoted(_ value: JSONValue) -> BridgeToolResult {
        BridgeWorkspaceQuote.answer(value, preamble: BridgeWorkspaceQuote.lists("decisions agents asked the owner to make"))
    }

    static func own(_ identity: BridgeIdentity) -> (WorkspaceID, SessionID)? {
        guard identity.role == .workspace, let workspace = identity.workspaceID, let session = identity.sessionID else {
            return nil
        }
        return (workspace, session)
    }
}
