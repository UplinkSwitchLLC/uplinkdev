import Foundation

public typealias WorkspaceStatusPullRequest = @Sendable (Workspace, Store) async -> PullRequest?

public struct WorkspaceStatusTool: BridgeToolHandling {
    public static let name = "workspace_status"

    public static let forge: WorkspaceStatusPullRequest = { workspace, store in
        await WorkspaceListTool().pullRequest(for: workspace, store: store)
    }

    private let readPullRequest: WorkspaceStatusPullRequest

    public init(readPullRequest: @escaping WorkspaceStatusPullRequest = WorkspaceStatusTool.forge) {
        self.readPullRequest = readPullRequest
    }

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: WorkspaceStatusTool.name,
        description: """
            One structured answer about one workspace, for following a workspace you started \
            without asking its agent anything: its state and setup state; each chat's agent, model, \
            effort, permission mode and session state (idle, running, waiting, failed or cancelled), \
            whether it waits on a permission prompt or a question and what that asks, the last \
            turn's result subtype and stop cause, how many turns it has run and what it has cost; \
            messages queued for it; the diff against its base (files, additions, deletions), how \
            far it is ahead of and behind that base and whether the tree is dirty; the pull or \
            merge request for its branch with its checks; and when anything last changed.

            Without 'workspace' it reads your own. Pass 'workspace' with an id from workspace_list \
            or workspace_start, or a name no other active workspace shares. It reads the same \
            workspaces workspace_diff reads. Asking the forge about the pull request costs one gh \
            or glab call, cached for a minute. It reads and changes nothing. Another workspace's \
            answer arrives between untrusted content markers, because its names and messages were \
            written by whoever worked there.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                BridgeReadTarget.argument: BridgeReadTarget.schemaProperty,
                BridgeProfileReach.argument: BridgeProfileReach.schemaProperty,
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
            let workspace = target.workspace
            let project = try await store.repo(id: workspace.repoID)
            var pullRequest: PullRequest?
            if FileManager.default.fileExists(atPath: workspace.path) {
                pullRequest = await readPullRequest(workspace, store)
            }
            let answer = try await WorkspaceStatusReport.assemble(
                workspace, project: project, store: store, pullRequest: pullRequest
            )
            guard target.other != nil else { return .json(answer) }
            return BridgeWorkspaceQuote.answer(
                target.profile.map { BridgeProfileReach.tagged(answer, profile: $0) } ?? answer,
                preamble: BridgeWorkspaceQuote.preamble(BridgeWorkspaceQuote.chats(in: workspace), for: target)
            )
        } catch {
            return .failure("UplinkDev could not read that workspace's status: \(error.readableMessage)")
        }
    }
}
