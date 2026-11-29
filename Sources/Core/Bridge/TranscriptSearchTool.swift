import Foundation

public struct TranscriptSearchTool: BridgeToolHandling {
    public static let name = "transcript_search"
    public static let defaultLimit = 10
    public static let maximumLimit = 50
    public static let matchesPerWorkspace = 3

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: TranscriptSearchTool.name,
        description: """
            Search the full text of UplinkDev's chats, archived workspaces included, and get back the \
            workspaces whose chats match, best first, each with how many messages matched and the \
            best few with the chat, its position and a snippet in which the matched words sit \
            between « and ». Words are matched whole or by their stem; put a phrase in double \
            quotes to match it exactly.

            From a workspace it searches that workspace's own chats only. The owner's clients search \
            every workspace in their profile, or the profile named by profile, or every profile with \
            'all' once those are open to them, each row then naming its profile; project narrows it to \
            one project. Each match carries a cursor: pass it with its chat id, the workspace and the \
            profile to chat_read to read on from that message. An archived workspace's matches are \
            snippets only, since chat_read reads live workspaces.

            The answer arrives between untrusted content markers, because every snippet was written \
            by an agent or a person working in that workspace. Read only.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "query": .object([
                    "type": .string("string"),
                    "description": .string("The words to look for, at least two letters."),
                ]),
                "project": .object([
                    "type": .string("string"),
                    "description": .string("Narrow it to one project, by name or path. The owner's clients only."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("How many workspaces, 1 to \(TranscriptSearchTool.maximumLimit). Default \(TranscriptSearchTool.defaultLimit)."),
                ]),
                BridgeProfileReach.argument: BridgeProfileReach.listSchemaProperty,
            ]),
            "required": .array([.string("query")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        let query = (request.stringParam("query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard TranscriptSearch.matchExpression(for: query) != nil else {
            return .failure("transcript_search needs a query with at least one word of two letters or more.")
        }
        let limit = min(max(request.param("limit")?.intValue ?? Self.defaultLimit, 1), Self.maximumLimit)
        do {
            let allowed: @Sendable (Workspace) -> Bool
            let profiles: [Profile]
            switch try await scope(request, as: identity, store: store) {
            case .refused(let sentence): return .failure(sentence)
            case .keeping(let keep, let reached):
                allowed = keep
                profiles = reached
            }
            let every = try await store.workspaces(includeArchived: true)
            let kept = Dictionary(uniqueKeysWithValues: every.filter(allowed).map { ($0.id, $0) })
            let found = try await store.searchTranscripts(query, within: Set(kept.keys))
            let projects = Dictionary(uniqueKeysWithValues: try await store.repos().map { ($0.id, $0) })
            var rows: [JSONValue] = []
            for group in found.prefix(limit) {
                guard let workspace = kept[group.workspaceID] else { continue }
                let project = projects[workspace.repoID]
                let row = Self.row(group, workspace: workspace, project: project)
                let owner = profiles.first { $0.id == project?.profileID }
                rows.append(owner.map { BridgeProfileReach.tagged(row, profile: $0) } ?? row)
            }
            let answer: JSONValue = .object([
                "query": .string(query),
                "workspaces": .array(rows),
                "count": .integer(rows.count),
                "index_complete": .bool(!(try await store.isTranscriptIndexIncomplete())),
            ])
            return BridgeWorkspaceQuote.answer(answer, preamble: BridgeWorkspaceQuote.lists("chat messages matching a search"))
        } catch {
            return .failure("UplinkDev could not search its chats: \(error.readableMessage)")
        }
    }

    enum Scope {
        case keeping(@Sendable (Workspace) -> Bool, profiles: [Profile])
        case refused(String)
    }

    private func scope(
        _ request: MCPRequest, as identity: BridgeIdentity, store: Store
    ) async throws -> Scope {
        if identity.role == .workspace {
            guard request.param(BridgeProfileReach.argument) == nil, request.param("project") == nil else {
                return .refused("From a workspace, transcript_search reads that workspace's own chats, so it takes no profile or project.")
            }
            guard let own = identity.workspaceID else { return .refused("This connection has no workspace of its own.") }
            return .keeping({ $0.id == own }, profiles: [])
        }
        let choice: BridgeProfileChoice
        switch try await BridgeProfileReach.choice(request, allowsEvery: true, for: .talk, as: identity, store: store) {
        case .failure(let trouble): return .refused(trouble.sentence)
        case .success(let resolved): choice = resolved
        }
        let every = try await store.repos()
        var projects = choice.profiles.isEmpty
            ? try await BridgeProfileScope.repos(for: identity, store: store)
            : choice.profiles.flatMap { ProfileScope.repos(every, in: $0.id) }
        if let named = request.stringParam("project")?.trimmingCharacters(in: .whitespacesAndNewlines), !named.isEmpty {
            guard case .found(let project) = BridgeProjectLookup.find(named, in: projects) else {
                return .refused(
                    "No project called '\(WorkspaceMessage.oneLine(named))' can be searched there, or the name is "
                        + "shared. Call project_list with the same profile for its ids."
                )
            }
            projects = [project]
        }
        let ids = Set(projects.map(\.id))
        return .keeping({ ids.contains($0.repoID) }, profiles: choice.profiles)
    }

    static func row(_ group: TranscriptWorkspaceMatches, workspace: Workspace, project: Repo?) -> JSONValue {
        .object([
            "workspace_id": .string(workspace.id.rawValue),
            "workspace": .string(workspace.name),
            "project": .string(project?.name ?? ""),
            "archived": .bool(workspace.state == .archived),
            "readable_with_chat_read": .bool(workspace.state != .archived),
            "matched_messages": .integer(group.total),
            "matches": .array(group.matches.prefix(matchesPerWorkspace).map { match in
                .object([
                    "chat_id": .string(match.sessionID.rawValue),
                    "chat": .string(match.sessionTitle),
                    "seq": .integer(match.seq),
                    "cursor": .string("\(match.sessionID.rawValue):\(match.seq):0"),
                    "kind": .string(match.kind.rawValue),
                    "at": .string(match.createdAt.formatted(.iso8601)),
                    "snippet": .string(snippet(match.snippet)),
                ])
            }),
        ])
    }

    static func snippet(_ snippet: TranscriptSnippet) -> String {
        snippet.segments.map { $0.isMatch ? "«\($0.text)»" : $0.text }.joined()
    }
}
