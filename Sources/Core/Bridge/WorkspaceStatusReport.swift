import Foundation

public enum WorkspaceStatusReport {
    public struct Tree: Sendable, Equatable {
        public var files: Int
        public var additions: Int
        public var deletions: Int
        public var ahead: Int
        public var behind: Int
        public var dirty: Bool

        public init(files: Int, additions: Int, deletions: Int, ahead: Int, behind: Int, dirty: Bool) {
            self.files = files
            self.additions = additions
            self.deletions = deletions
            self.ahead = ahead
            self.behind = behind
            self.dirty = dirty
        }

        public var json: JSONValue {
            .object([
                "files": .integer(files),
                "additions": .integer(additions),
                "deletions": .integer(deletions),
                "ahead": .integer(ahead),
                "behind": .integer(behind),
                "dirty": .bool(dirty),
            ])
        }
    }

    public static func tree(of workspace: Workspace) async -> Result<Tree, WorkspaceStatusTrouble> {
        guard FileManager.default.fileExists(atPath: workspace.path) else { return .failure(.worktreeGone) }
        do {
            let stat = try await Git.diffStat(worktree: workspace.path, base: workspace.baseBranch)
            let local = try await Git.localWork(worktree: workspace.path)
            let counts = try await Git.check(
                ["rev-list", "--left-right", "--count", "\(workspace.baseBranch)...HEAD", "--"], in: workspace.path
            ).trimmed.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            return .success(Tree(
                files: stat.files, additions: stat.additions, deletions: stat.deletions,
                ahead: counts.count == 2 ? counts[1] : 0, behind: counts.count == 2 ? counts[0] : 0,
                dirty: local.modifiedFiles + local.untrackedFiles > 0
            ))
        } catch {
            return .failure(.git(error.readableMessage))
        }
    }

    public static func chat(_ session: Session, in workspace: Workspace, store: Store) async throws -> JSONValue {
        let asks = try await store.pendingPermissionAsks(sessionID: session.id)
        let pending = Delivery.messages(in: try await store.pendingDeliveries(sessionID: session.id))
        guard case .object(var row) = WorkspaceListTool().row(
            for: session, in: workspace, asks: asks, pending: pending.count
        ) else { return .null }
        row["model"] = .string(session.model)
        row["effort"] = .string(session.effort)
        row["permission_mode"] = .string(session.permissionMode.rawValue)
        row["subagent"] = .bool(session.parentSessionID != nil)
        row["waiting_on"] = waitingOn(asks, decision: await DecisionBook.holdsChat(session.id, in: store))
        row["turns"] = .integer(try await store.messageCount(sessionID: session.id, kind: .result))
        row["last_turn"] = try await lastTurn(of: session, store: store)
        row["updated_at"] = .string(session.updatedAt.formatted(.iso8601))
        return .object(row)
    }

    static func waitingOn(_ asks: [PendingPermissionAsk], decision: Decision? = nil) -> JSONValue {
        guard let first = asks.first else {
            guard let decision, decision.isOpen else { return .null }
            return .object([
                "kind": .string("decision"),
                "tool": .string(DecisionAskTool.name),
                "summary": .string(decision.question),
                "decision_id": .string(decision.id.rawValue),
            ])
        }
        return .object([
            "kind": .string(first.ask.isQuestion ? "question" : "permission"),
            "tool": .string(first.ask.label),
            "summary": .string(first.ask.summary),
        ])
    }

    static func lastTurn(of session: Session, store: Store) async throws -> JSONValue {
        guard let row = try await store.latestMessage(sessionID: session.id, kind: .result),
              case .result(let result)? = AgentEvent.decode(line: String(decoding: row.payload, as: UTF8.self))
        else { return .null }
        let newest = try await store.nextSeq(sessionID: session.id)
        let reading = try await store.lastTurnReading(sessionID: session.id, agent: session.agentKind, newestSeq: newest)
        return .object([
            "subtype": .string(result.subtype),
            "is_error": .bool(result.isError),
            "stop_reason": result.stopReason.map(JSONValue.string) ?? .null,
            "terminal_reason": result.terminalReason.map(JSONValue.string) ?? .null,
            "stop_cause": .string(reading.cause == .usageLimit ? "usage_limit" : "other"),
            "num_turns": .integer(result.numTurns),
            "duration_ms": .integer(result.durationMS),
            "ended_at": .string(row.createdAt.formatted(.iso8601)),
        ])
    }

    public static func assemble(
        _ workspace: Workspace, project: Repo?, store: Store, pullRequest: PullRequest?
    ) async throws -> JSONValue {
        let sessions = try await store.sessions(workspaceID: workspace.id)
        var chats: [JSONValue] = []
        var cost = 0.0
        var queued = 0
        var updated = workspace.lastActivityAt
        for session in sessions {
            chats.append(try await chat(session, in: workspace, store: store))
            cost += session.costUSD
            queued += Delivery.messages(in: try await store.pendingDeliveries(sessionID: session.id)).count
            updated = max(updated, session.updatedAt)
        }

        var answer: [String: JSONValue] = [
            "id": .string(workspace.id.rawValue),
            "name": .string(workspace.name),
            "branch": .string(workspace.branch),
            "base_branch": .string(workspace.baseBranch),
            "path": .string(workspace.path),
            "state": .string(workspace.state.rawValue),
            "setup_state": .string(workspace.setupState.rawValue),
            "orchestrator": .bool(workspace.isOrchestrator),
            "started_by": workspace.origin.parentWorkspaceID.map { .string($0.rawValue) } ?? .string("owner"),
            "chats": .array(chats),
            "cost_usd": .number(cost),
            "queued_messages": .integer(queued),
            "updated_at": .string(updated.formatted(.iso8601)),
        ]
        if let project { answer["project"] = .string(project.name) }
        answer["comment"] = WorkspaceCommentBook.json(await WorkspaceCommentBook.comment(for: workspace.id, in: store))

        switch await tree(of: workspace) {
        case .success(let tree):
            answer["tree"] = tree.json
        case .failure(let trouble):
            answer["tree"] = .null
            answer["tree_note"] = .string(trouble.sentence)
        }

        if let pullRequest {
            answer["pull_request"] = await WorkspaceListTool().row(for: pullRequest, in: workspace)
        } else {
            answer["pull_request"] = .null
        }
        return .object(answer)
    }
}

public enum WorkspaceStatusTrouble: Error, Sendable, Equatable {
    case worktreeGone
    case git(String)

    public var sentence: String {
        switch self {
        case .worktreeGone: "The worktree is not on disk, so there is no diff, no ahead or behind, and no dirty state to read."
        case .git(let message): "git could not read the worktree: \(message)"
        }
    }
}
