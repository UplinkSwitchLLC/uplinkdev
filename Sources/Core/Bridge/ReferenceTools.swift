import Foundation

struct ReferenceToolRefusal: Error {
    let sentence: String
}

extension Result where Failure == ReferenceToolRefusal {
    static func refused(_ sentence: String) -> Self { .failure(ReferenceToolRefusal(sentence: sentence)) }
}

enum ReferenceToolSupport {
    static let referenceArgument = "reference"

    static let referenceProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string(
            "A link to an issue, pull request or merge request on GitHub, GitLab or Bitbucket, a Jira browse "
                + "link, a Linear issue link, a Jira style key such as KAN-641, or #12 or !12 for a number on the "
                + "workspace's own project. Up to \(WorkspaceReference.maximumURLLength) characters."
        ),
    ])

    static let writeWorkspaceProperty: JSONValue = .object([
        "type": .string("string"),
        "description": .string(
            "Which workspace, by id or by a name no other workspace shares. From an agent working in a workspace, "
                + "only its own; leave it out for yours. From the owner's own client, any workspace, archived ones included."
        ),
    ])

    static func given(_ request: MCPRequest, tool: String) -> Result<String, ReferenceToolRefusal> {
        guard let raw = request.param(referenceArgument), raw != .null else {
            return .refused("\(tool) needs 'reference': a link, a key such as KAN-641, or #12.")
        }
        guard let text = raw.stringValue else {
            return .refused("\(tool) takes 'reference' as a string.")
        }
        return .success(text)
    }

    static func context(
        for text: String, repo: Repo?, store: Store
    ) async -> WorkspaceReferenceContext {
        var context = WorkspaceReferenceContext(jiraSite: await WorkspaceReferenceSite.load(from: store))
        if WorkspaceReferenceParser.isNumberShaped(text), let repo {
            context.forge = await Forge.repository(forDirectory: repo.path)
        }
        return context
    }

    static func writable(
        _ request: MCPRequest, as identity: BridgeIdentity, store: Store, tool: String
    ) async -> Result<Workspace, ReferenceToolRefusal> {
        var named: String?
        if let raw = request.param(BridgeReadTarget.argument), raw != .null {
            guard let text = raw.stringValue else { return .refused("\(tool) takes 'workspace' as a string.") }
            named = AgentStartTool.text(text)
        }
        do {
            guard identity.role == .owner else {
                guard let own = identity.workspaceID else {
                    return .refused(BridgeWorkspaceScope.refusal(tool: tool, doing: "changes"))
                }
                guard let workspace = try await store.workspace(id: own) else {
                    return .refused("UplinkDev no longer has the workspace this connection speaks for, so nothing changed.")
                }
                if let named, named.caseInsensitiveCompare(own.rawValue) != .orderedSame,
                   named.caseInsensitiveCompare(workspace.name) != .orderedSame {
                    return .refused(
                        "\(tool) changes only the workspace you are in, and '\(WorkspaceMessage.oneLine(named))' is "
                            + "not it. Leave 'workspace' out. Retrying with the same value will fail the same way."
                    )
                }
                return .success(workspace)
            }
            guard let named else {
                return .refused("\(tool) needs 'workspace' from a client that is not working in one: the id workspace_list reports.")
            }
            let all = try await BridgeProfileScope.workspaces(for: identity, store: store, includeArchived: true)
            switch BridgeWorkspaceLookup.find(named, among: all) {
            case .found(let workspace): return .success(workspace)
            case .unknown: return .refused(BridgeWorkspaceLookup.unknown(named, known: all.filter { $0.state != .archived }.map(\.name)))
            case .ambiguous(let matches): return .refused(BridgeWorkspaceLookup.ambiguous(named, ids: matches.map(\.id.rawValue)))
            }
        } catch {
            return .refused("UplinkDev could not read its workspaces: \(error.readableMessage)")
        }
    }

    static func row(_ reference: WorkspaceReference) -> JSONValue {
        var fields: [String: JSONValue] = [
            "provider": .string(reference.provider.rawValue),
            "kind": .string(reference.kind.rawValue),
            "label": .string(reference.label),
            "host": .string(reference.host),
            "path": .string(reference.path),
            "url": reference.url.map(JSONValue.string) ?? .null,
            "added_by": .string(reference.addedBy.rawValue),
            "inferred": .bool(reference.addedBy == .branch),
            "added_at": reference.addedAt.map { .string($0.formatted(.iso8601)) } ?? .null,
        ]
        if let number = reference.number { fields["number"] = .integer(number) }
        if let key = reference.key { fields["key"] = .string(key) }
        return .object(fields)
    }

    static func author(_ identity: BridgeIdentity) -> WorkspaceReferenceAuthor {
        identity.role == .owner ? .owner : .agent
    }

    static func listed(_ noun: String) -> String {
        BridgeWorkspaceQuote.lists(noun)
    }
}

public struct ReferenceListTool: BridgeToolHandling {
    public static let name = "reference_list"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: ReferenceListTool.name,
        description: """
            The issues, pull requests, merge requests and Jira or Linear keys linked to a workspace, each with \
            its link when one is known and who added it. A Jira style key in the branch name, such as \
            feat/KAN-641-cli, is listed as inferred: it is read from the branch and never saved. Leave \
            'workspace' out for your own. Another workspace is read under the same rules as chat_read, and \
            its answer is marked as untrusted. Read only.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                BridgeReadTarget.argument: BridgeReadTarget.schemaProperty,
                BridgeProfileReach.argument: BridgeProfileReach.schemaProperty,
            ]),
            "required": .array([]),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        do {
            let workspace: Workspace
            let quoted: Bool
            var crossed: BridgeReadTarget?
            let namesProfile = request.param(BridgeProfileReach.argument).map { $0 != .null } ?? false
            if identity.role == .owner, !namesProfile {
                switch await ReferenceToolSupport.writable(request, as: identity, store: store, tool: Self.name) {
                case .failure(let refusal): return .failure(refusal.sentence)
                case .success(let found): workspace = found
                }
                quoted = true
                crossed = .named(workspace)
            } else {
                switch try await BridgeReadTarget.resolve(request, as: identity, store: store) {
                case .failure(let trouble): return .failure(trouble.sentence(tool: Self.name))
                case .success(let target):
                    workspace = target.workspace
                    quoted = target.other != nil
                    crossed = target
                }
            }
            let references = await WorkspaceReferenceBook.references(for: workspace, in: store)
            var answer: [String: JSONValue] = [
                "workspace_id": .string(workspace.id.rawValue),
                "name": .string(workspace.name),
                "branch": .string(workspace.branch),
                "state": .string(workspace.state.rawValue),
                "references": .array(references.map(ReferenceToolSupport.row)),
                "count": .integer(references.count),
            ]
            if let profile = crossed?.profile { answer["profile"] = .string(profile.name) }
            guard quoted, let crossed else { return .json(.object(answer)) }
            return BridgeWorkspaceQuote.answer(
                .object(answer),
                preamble: BridgeWorkspaceQuote.preamble(ReferenceToolSupport.listed("the links of one workspace"), for: crossed)
            )
        } catch {
            return .failure("UplinkDev could not read that workspace's links: \(error.readableMessage)")
        }
    }
}

public struct ReferenceAddTool: BridgeToolHandling {
    public static let name = "reference_add"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: ReferenceAddTool.name,
        description: """
            Link an issue, pull request, merge request or Jira or Linear key to a workspace, so the owner can \
            open it from the workspace and find the workspace again by pasting the link or the key. The link \
            is normalised: its query and fragment are dropped, and a link carrying a user name or password is \
            refused. Adding one that is already linked changes nothing and says so. At most \
            \(WorkspaceReference.maximumPerWorkspace) per workspace. From an agent, only its own workspace.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                ReferenceToolSupport.referenceArgument: ReferenceToolSupport.referenceProperty,
                BridgeReadTarget.argument: ReferenceToolSupport.writeWorkspaceProperty,
            ]),
            "required": .array([.string(ReferenceToolSupport.referenceArgument)]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        let text: String
        switch ReferenceToolSupport.given(request, tool: Self.name) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let found): text = found
        }
        let workspace: Workspace
        switch await ReferenceToolSupport.writable(request, as: identity, store: store, tool: Self.name) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let found): workspace = found
        }
        let repo = try? await store.repo(id: workspace.repoID)
        let context = await ReferenceToolSupport.context(for: text, repo: repo, store: store)
        let reference: WorkspaceReference
        switch WorkspaceReferenceParser.parse(text, context: context) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let parsed): reference = parsed
        }
        do {
            let outcome = try await WorkspaceReferenceBook.add(
                reference, to: workspace.id, by: ReferenceToolSupport.author(identity), in: store
            )
            switch outcome {
            case .full:
                return .failure(outcome.sentence)
            case .added(let saved), .alreadyThere(let saved):
                let added: Bool = if case .added = outcome { true } else { false }
                return .json(.object([
                    "workspace_id": .string(workspace.id.rawValue),
                    "added": .bool(added),
                    "reference": ReferenceToolSupport.row(saved.resolved(jiraSite: context.jiraSite)),
                    "note": .string(outcome.sentence),
                ]))
            }
        } catch {
            return .failure("UplinkDev could not save that link: \(error.readableMessage)")
        }
    }
}

public struct ReferenceRemoveTool: BridgeToolHandling {
    public static let name = "reference_remove"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: ReferenceRemoveTool.name,
        description: """
            Remove a link from a workspace, named by the same link or key reference_add was given or any \
            spelling of it that normalises to the same thing. Removing one that is not linked changes nothing \
            and says so. A key read from the branch name cannot be removed. From an agent, only its own workspace.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                ReferenceToolSupport.referenceArgument: ReferenceToolSupport.referenceProperty,
                BridgeReadTarget.argument: ReferenceToolSupport.writeWorkspaceProperty,
            ]),
            "required": .array([.string(ReferenceToolSupport.referenceArgument)]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        let text: String
        switch ReferenceToolSupport.given(request, tool: Self.name) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let found): text = found
        }
        let workspace: Workspace
        switch await ReferenceToolSupport.writable(request, as: identity, store: store, tool: Self.name) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let found): workspace = found
        }
        let repo = try? await store.repo(id: workspace.repoID)
        let context = await ReferenceToolSupport.context(for: text, repo: repo, store: store)
        let reference: WorkspaceReference
        switch WorkspaceReferenceParser.parse(text, context: context) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let parsed): reference = parsed
        }
        do {
            let outcome = try await WorkspaceReferenceBook.remove(reference, from: workspace, in: store)
            let removed: Bool = if case .removed = outcome { true } else { false }
            let shown: WorkspaceReference = switch outcome {
            case .removed(let found), .absent(let found), .fromBranch(let found): found
            }
            return .json(.object([
                "workspace_id": .string(workspace.id.rawValue),
                "removed": .bool(removed),
                "reference": ReferenceToolSupport.row(shown),
                "note": .string(outcome.sentence),
            ]))
        } catch {
            return .failure("UplinkDev could not remove that link: \(error.readableMessage)")
        }
    }
}

public struct ReferenceFindTool: BridgeToolHandling {
    public static let name = "reference_find"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: ReferenceFindTool.name,
        description: """
            Find the workspaces linked to an issue, pull request, merge request or key: pass the link or the \
            key, such as https://gitlab.com/group/project/-/merge_requests/12 or KAN-641. A Jira style key in a \
            branch name counts, and so does the pull or merge request UplinkDev has recorded for a workspace. \
            #12 or !12 is read against each workspace's own project. Active workspaces come first, archived ones \
            follow and are marked. Only the caller's profile is searched unless 'profile' names another this \
            connection can reach. Plain words that are neither a link nor a key are refused. Read only.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                ReferenceToolSupport.referenceArgument: ReferenceToolSupport.referenceProperty,
                BridgeProfileReach.argument: BridgeProfileReach.listSchemaProperty,
            ]),
            "required": .array([.string(ReferenceToolSupport.referenceArgument)]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        let text: String
        switch ReferenceToolSupport.given(request, tool: Self.name) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let found): text = found
        }
        do {
            let choice: BridgeProfileChoice
            switch try await BridgeProfileReach.choice(request, allowsEvery: true, for: .read, as: identity, store: store) {
            case .failure(let trouble): return .failure(trouble.sentence)
            case .success(let resolved): choice = resolved
            }
            let reached = choice.profiles
            let every = try await store.repos()
            let workspaces: [Workspace]
            let projects: [Repo]
            if reached.isEmpty {
                workspaces = try await BridgeProfileScope.workspaces(for: identity, store: store, includeArchived: true)
                projects = try await BridgeProfileScope.repos(for: identity, store: store)
            } else {
                let all = try await store.workspaces(includeArchived: true)
                workspaces = reached.flatMap { ProfileScope.workspaces(all, repos: every, in: $0.id) }
                projects = reached.flatMap { ProfileScope.repos(every, in: $0.id) }
            }
            var forges: [RepoID: ForgeRepository] = [:]
            if WorkspaceReferenceParser.isNumberShaped(text) || text.contains("://") {
                let used = Set(workspaces.map(\.repoID))
                for project in projects where used.contains(project.id) {
                    forges[project.id] = await Forge.repository(forDirectory: project.path)
                }
            }
            let found: [WorkspaceReferenceMatch]
            switch WorkspaceReferenceFinder.find(
                text, among: workspaces, stored: await WorkspaceReferenceBook.all(in: store), forges: forges,
                jiraSite: await WorkspaceReferenceSite.load(from: store)
            ) {
            case .failure(let refusal): return .failure(refusal.sentence)
            case .success(let matches): found = matches
            }
            let names = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
            let rows: [JSONValue] = found.map { match in
                var row: [String: JSONValue] = [
                    "workspace_id": .string(match.workspace.id.rawValue),
                    "name": .string(match.workspace.name),
                    "branch": .string(match.workspace.branch),
                    "path": .string(match.workspace.path),
                    "state": .string(match.workspace.state.rawValue),
                    "archived": .bool(match.isArchived),
                    "matched": ReferenceToolSupport.row(match.reference),
                ]
                if let project = names[match.workspace.repoID] {
                    row["project"] = .object(["id": .string(project.id.rawValue), "name": .string(project.name)])
                }
                let listed: JSONValue = .object(row)
                let owner = reached.first { $0.id == names[match.workspace.repoID]?.profileID }
                return owner.map { BridgeProfileReach.tagged(listed, profile: $0) } ?? listed
            }
            let answer: JSONValue = .object([
                "workspaces": .array(rows),
                "count": .integer(rows.count),
                "note": .string(rows.isEmpty
                    ? "No workspace here is linked to that, archived ones included."
                    : "Active workspaces come first; archived ones are marked and have no worktree on disk."),
            ])
            let preamble = ReferenceToolSupport.listed("workspaces")
            return BridgeWorkspaceQuote.answer(
                answer, preamble: reached.isEmpty ? preamble : BridgeWorkspaceQuote.fromAnotherProfile + preamble
            )
        } catch {
            return .failure("UplinkDev could not search its workspaces: \(error.readableMessage)")
        }
    }
}
