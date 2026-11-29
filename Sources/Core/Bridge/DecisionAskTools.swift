import Foundation

public struct DecisionAskTool: BridgeToolHandling {
    public static let name = "decision_ask"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace]

    public let tool = BridgeTool(
        name: DecisionAskTool.name,
        description: """
            Ask the owner to make a decision that is theirs to make, instead of guessing or stopping without a \
            word: which approach to take, whether something may be deleted, whether to ship now or wait. Give a \
            short question, two to six options each with a short label, and optionally a longer detail and a \
            description per option. The owner sees it as a card in this chat, in the Fleet window and as a \
            notification, and answers with one click from wherever they are.

            It returns at once with the decision's id. The answer arrives in this chat later, as a message of its \
            own that starts a turn here, so do not poll and do not guess the answer: carry on only with work that \
            does not depend on it, or end your turn. While it is open, workspace_status reports this chat as \
            waiting on the owner, and a queued task holding this chat counts as needing the owner.

            Pass allow_text true when a written answer makes sense as well as, or instead of, an option. \
            expires_in_minutes (at most 10080, seven days) closes it unanswered; you are then told it expired. \
            At most \(Decision.openPerChat) open decisions per chat and \(Decision.openPerWorkspace) per workspace.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "question": .object([
                    "type": .string("string"),
                    "description": .string("The choice, in a sentence or two. At most \(Decision.maximumQuestion) characters."),
                ]),
                "detail": .object([
                    "type": .string("string"),
                    "description": .string("Optional background the owner needs to choose well. At most \(Decision.maximumDetail) characters."),
                ]),
                "options": .object([
                    "type": .string("array"),
                    "description": .string(
                        "Two to six options. Each is an object with 'label' (at most \(Decision.maximumLabel) characters, "
                            + "one line) and an optional 'description', or a plain string used as the label."
                    ),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "label": .object(["type": .string("string")]),
                            "description": .object(["type": .string("string")]),
                        ]),
                        "required": .array([.string("label")]),
                    ]),
                ]),
                "allow_text": .object([
                    "type": .string("boolean"),
                    "description": .string("Whether the owner may answer in words as well as, or instead of, an option. Defaults to false."),
                ]),
                "expires_in_minutes": .object([
                    "type": .string("integer"),
                    "description": .string("Optional. Close the decision unanswered after this many minutes, at most 10080."),
                ]),
            ]),
            "required": .array([.string("question"), .string("options")]),
            "additionalProperties": .bool(false),
        ])
    )

    static func options(_ raw: JSONValue?) -> [DecisionOption]? {
        guard let items = raw?.arrayValue else { return nil }
        var options: [DecisionOption] = []
        for item in items {
            if let label = item.stringValue {
                options.append(DecisionOption(label: label))
            } else if let label = item["label"]?.stringValue {
                options.append(DecisionOption(label: label, description: item["description"]?.stringValue))
            } else {
                return nil
            }
        }
        return options
    }

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let (workspaceID, sessionID) = DecisionToolSupport.own(identity) else {
            return .failure(DecisionRefusal.notAWorkspaceChat.sentence)
        }
        guard let question = request.stringParam("question") else { return .failure(DecisionRefusal.noQuestion.sentence) }
        guard let options = Self.options(request.param("options")) else {
            return .failure(
                "decision_ask needs 'options': a list of two to six objects, each with a short 'label', or plain strings."
            )
        }
        var minutes: Int?
        if let raw = request.param("expires_in_minutes"), raw != .null {
            guard let given = raw.intValue else { return .failure(DecisionRefusal.badExpiry.sentence) }
            minutes = given
        }
        let asked = DecisionRequest(
            question: question,
            detail: request.stringParam("detail"),
            options: options,
            allowsText: request.param("allow_text")?.boolValue ?? false,
            expiresInMinutes: minutes
        )
        let decision: Decision
        switch asked.decision(in: workspaceID, chat: sessionID) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let made): decision = made
        }
        do {
            guard let chat = try await store.session(id: sessionID), chat.workspaceID == workspaceID, chat.archivedAt == nil,
                  let workspace = try await store.workspace(id: workspaceID), workspace.state != .archived
            else {
                return .failure("UplinkDev no longer has the chat this connection speaks for, so nothing was asked.")
            }
            switch try await DecisionBook.add(decision, in: store) {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let saved):
                guard case .object(var answer) = DecisionToolSupport.row(saved) else {
                    return .failure(DecisionRefusal.unreadable("the decision could not be shown").sentence)
                }
                answer["note"] = .string(DecisionMessage.askedNote)
                return .json(.object(answer))
            }
        } catch {
            return .failure(DecisionRefusal.unreadable(error.readableMessage).sentence)
        }
    }
}

public struct DecisionStatusTool: BridgeToolHandling {
    public static let name = "decision_status"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace]

    public let tool = BridgeTool(
        name: DecisionStatusTool.name,
        description: """
            Where this workspace's own decisions stand: open, answered (which option, any note, by whom and \
            when), withdrawn or expired, newest first, kept for 30 days after they close. Pass 'decision' for \
            one. Read only.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([DecisionToolSupport.decisionArgument: DecisionToolSupport.decisionProperty]),
            "required": .array([]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let (workspaceID, _) = DecisionToolSupport.own(identity) else {
            return .failure(DecisionRefusal.notAWorkspaceChat.sentence)
        }
        let own = await DecisionBook.all(in: store).filter { $0.workspaceID == workspaceID }
            .sorted { $0.createdAt > $1.createdAt }
        if let given = DecisionToolSupport.given(request) {
            guard let found = DecisionBook.find(given, among: own) else {
                return .failure(DecisionRefusal.unknown(given).sentence)
            }
            return .json(DecisionToolSupport.row(found))
        }
        return .json(.object([
            "decisions": .array(own.map { DecisionToolSupport.row($0) }),
            "open": .integer(own.count(where: \.isOpen)),
            "count": .integer(own.count),
        ]))
    }
}

public struct DecisionWithdrawTool: BridgeToolHandling {
    public static let name = "decision_withdraw"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace]

    public let tool = BridgeTool(
        name: DecisionWithdrawTool.name,
        description: """
            Take back an open decision this workspace asked, because it no longer matters or you found the \
            answer yourself. The card goes from the owner's screens and nothing is delivered. A decision \
            already answered, withdrawn or expired is left as it is and the answer says so.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([DecisionToolSupport.decisionArgument: DecisionToolSupport.decisionProperty]),
            "required": .array([.string(DecisionToolSupport.decisionArgument)]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let (workspaceID, _) = DecisionToolSupport.own(identity) else {
            return .failure(DecisionRefusal.notAWorkspaceChat.sentence)
        }
        guard let given = DecisionToolSupport.given(request) else { return DecisionToolSupport.needsDecision(Self.name) }
        let own = await DecisionBook.all(in: store).filter { $0.workspaceID == workspaceID }
        guard let found = DecisionBook.find(given, among: own) else {
            return .failure(DecisionRefusal.unknown(given).sentence)
        }
        do {
            switch try await DecisionBook.withdraw(found.id, in: store) {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let withdrawn): return .json(DecisionToolSupport.row(withdrawn))
            }
        } catch {
            return .failure(DecisionRefusal.unreadable(error.readableMessage).sentence)
        }
    }
}
