import Foundation

public struct WorkspaceCommentTool: BridgeToolHandling {
    public static let name = "workspace_comment"

    public init() {}

    public let roles: Set<BridgeRole> = [.workspace, .owner]

    public let tool = BridgeTool(
        name: WorkspaceCommentTool.name,
        description: """
            Set the one line comment shown with a workspace in UplinkDev's sidebar, workspace_list and \
            workspace_status: where the work stands, in a few words, such as "waiting on review of !34" \
            or "blocked: needs the staging key". At most \(WorkspaceComment.maximumLength) characters on \
            one line; a longer one is cut. An empty text clears it.

            From a workspace it sets that workspace's own comment and no other. The owner's clients name \
            the workspace by id or by a name no other active workspace shares. Replace the comment when \
            the state changes rather than adding to it, and clear it when the work is done.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "text": .object([
                    "type": .string("string"),
                    "description": .string("The comment, or an empty string to clear it."),
                ]),
                BridgeReadTarget.argument: .object([
                    "type": .string("string"),
                    "description": .string("The owner's clients only: the workspace, by id or unique name."),
                ]),
            ]),
            "required": .array([.string("text")]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard let text = request.stringParam("text") else {
            return .failure("workspace_comment needs text, an empty string to clear the comment.")
        }
        do {
            let target: BridgeReadTarget
            switch try await BridgeReadTarget.resolve(request, as: identity, store: store) {
            case .failure(let trouble): return .failure(trouble.sentence(tool: Self.name))
            case .success(let found): target = found
            }
            if identity.role == .workspace, target.other != nil {
                return .failure("From a workspace, workspace_comment sets that workspace's own comment only.")
            }
            let saved = try await WorkspaceCommentBook.set(
                text, for: target.workspaceID, by: identity.role == .owner ? .owner : .agent, in: store
            )
            return .json(.object([
                "workspace_id": .string(target.workspaceID.rawValue),
                "comment": WorkspaceCommentBook.json(saved),
            ]))
        } catch {
            return .failure("UplinkDev could not save that comment: \(error.readableMessage)")
        }
    }
}
