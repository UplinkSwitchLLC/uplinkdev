import Foundation

public typealias IdleArchiveRunning = @Sendable () async -> IdleArchiveSweep?

public struct WorkspaceCleanupTool: BridgeToolHandling {
    public static let name = "workspace_cleanup"

    private let run: IdleArchiveRunning

    public init(_ run: @escaping IdleArchiveRunning) {
        self.run = run
    }

    public let roles: Set<BridgeRole> = [.owner]

    public let tool = BridgeTool(
        name: WorkspaceCleanupTool.name,
        description: """
            Which active workspaces the owner's idle archive would archive now, and why each other one \
            is kept: pinned, an orchestrator, used recently, an agent running or a message queued, \
            uncommitted changes, unpushed commits, or a branch never pushed. It reads the owner's \
            setting (Settings, Workspaces, Idle workspaces); pass days to ask what a different setting \
            would do, which changes nothing.

            Pass run: true to archive the ones it names, by the saved setting only, the way the hourly \
            sweep does: branches are kept, and each can be restored from the archive. Owner only.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "days": .object(["type": .string("integer"), "description": .string("Preview with this many idle days instead of the saved setting.")]),
                "run": .object(["type": .string("boolean"), "description": .string("Archive now by the saved setting.")]),
            ]),
            "required": .array([]),
            "additionalProperties": .bool(false),
        ])
    )

    public func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
        guard identity.role == .owner else { return .failure("workspace_cleanup is the owner's alone.") }
        let saved = await IdleArchive.load(from: store)
        if request.param("run")?.boolValue == true {
            guard request.param("days") == nil else {
                return .failure("run archives by the saved setting only, so it takes no days.")
            }
            guard saved.isEnabled else {
                return .failure("The idle archive is off. The owner turns it on in Settings, Workspaces, Idle workspaces.")
            }
            guard let sweep = await run() else { return .failure("UplinkDev is still starting up.") }
            return .json(.object([
                "archived": .array(sweep.archived.map(JSONValue.string)),
                "refused": .array(sweep.refused.map(JSONValue.string)),
            ]))
        }
        let policy = request.param("days")?.intValue.map { IdleArchive(days: $0) } ?? saved
        guard policy.isEnabled else {
            return .json(.object(["enabled": .bool(false), "note": .string("The idle archive is off; pass days to preview one.")]))
        }
        do {
            let rows = try await policy.preview(store: store)
            let projects = Dictionary(uniqueKeysWithValues: try await store.repos().map { ($0.id, $0.name) })
            let answer: JSONValue = .object([
                "enabled": .bool(saved.isEnabled),
                "days": .integer(policy.days ?? 0),
                "workspaces": .array(rows.map { row in
                    var fields: [String: JSONValue] = [
                        "id": .string(row.workspace.id.rawValue),
                        "name": .string(row.workspace.name),
                        "project": .string(projects[row.workspace.repoID] ?? ""),
                        "last_activity": .string(row.workspace.lastActivityAt.formatted(.iso8601)),
                    ]
                    switch row.verdict {
                    case .archive: fields["verdict"] = .string("archive")
                    case .keep(let reason):
                        fields["verdict"] = .string("keep")
                        fields["because"] = .string(reason.sentence)
                    }
                    return .object(fields)
                }),
            ])
            return BridgeWorkspaceQuote.answer(answer, preamble: BridgeWorkspaceQuote.lists("workspaces"))
        } catch {
            return .failure("UplinkDev could not read its workspaces: \(error.readableMessage)")
        }
    }
}
