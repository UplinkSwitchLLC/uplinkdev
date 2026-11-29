import Foundation

public struct WorkspaceReferenceMatch: Sendable, Hashable {
    public let workspace: Workspace
    public let reference: WorkspaceReference

    public var isArchived: Bool { workspace.state == .archived }
}

public enum WorkspaceReferenceFinder {
    public static func find(
        _ query: String,
        among workspaces: [Workspace],
        stored: [WorkspaceID: [WorkspaceReference]],
        forges: [RepoID: ForgeRepository] = [:],
        jiraSite: String? = nil
    ) -> Result<[WorkspaceReferenceMatch], WorkspaceReferenceRefusal> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WorkspaceReferenceParser.isReferenceShaped(trimmed) else {
            if trimmed.isEmpty { return .failure(.empty) }
            if trimmed.count > WorkspaceReference.maximumURLLength { return .failure(.tooLong) }
            return .failure(.notAReference(trimmed))
        }
        let byNumber = WorkspaceReferenceParser.isNumberShaped(trimmed)
        var shared: WorkspaceReference?
        if !byNumber {
            switch WorkspaceReferenceParser.parse(trimmed, context: WorkspaceReferenceContext(jiraSite: jiraSite)) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let reference): shared = reference
            }
        }
        var matches: [WorkspaceReferenceMatch] = []
        for workspace in workspaces {
            let forge = forges[workspace.repoID]
            let target: WorkspaceReference
            if let shared {
                target = shared
            } else if case .success(let resolved) = WorkspaceReferenceParser.parse(
                trimmed, context: WorkspaceReferenceContext(forge: forge)
            ) {
                target = resolved
            } else {
                continue
            }
            let held = candidates(for: workspace, stored: stored[workspace.id] ?? [], forge: forge, jiraSite: jiraSite)
            if let found = held.first(where: { $0.isSame(as: target) }) {
                matches.append(WorkspaceReferenceMatch(workspace: workspace, reference: found))
            }
        }
        return .success(matches.sorted { left, right in
            if left.isArchived != right.isArchived { return !left.isArchived }
            return left.workspace.lastActivityAt > right.workspace.lastActivityAt
        })
    }

    public static func matches(
        _ query: String,
        among workspaces: [Workspace],
        stored: [WorkspaceID: [WorkspaceReference]],
        jiraSite: String?
    ) -> [WorkspaceID: WorkspaceReference] {
        guard WorkspaceReferenceParser.isReferenceShaped(query), !WorkspaceReferenceParser.isNumberShaped(query),
              case .success(let found) = find(query, among: workspaces, stored: stored, jiraSite: jiraSite)
        else { return [:] }
        var byWorkspace: [WorkspaceID: WorkspaceReference] = [:]
        for match in found { byWorkspace[match.workspace.id] = match.reference }
        return byWorkspace
    }

    public static func candidates(
        for workspace: Workspace,
        stored: [WorkspaceReference],
        forge: ForgeRepository?,
        jiraSite: String?
    ) -> [WorkspaceReference] {
        var held = WorkspaceReferenceBook.references(for: workspace, stored: stored, jiraSite: jiraSite)
        if let number = workspace.pullRequestNumber, let forge {
            let marker = forge.kind == .gitLab ? "!" : "#"
            if case .success(let request) = WorkspaceReferenceParser.parse(
                marker + String(number), context: WorkspaceReferenceContext(forge: forge)
            ), !held.contains(where: { $0.isSame(as: request) }) {
                held.append(request.by(.branch, at: nil))
            }
        }
        return held
    }
}
