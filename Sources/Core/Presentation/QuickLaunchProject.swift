import Foundation

public enum QuickLaunchProject {
    public static func front(selected: Workspace?, workspaces: [Workspace], repos: [Repo]) -> Repo? {
        let byID = Dictionary(repos.map { ($0.id, $0) }) { first, _ in first }
        if let selected, let repo = byID[selected.repoID] { return repo }
        let latest = workspaces
            .filter { byID[$0.repoID] != nil }
            .max { $0.lastActivityAt < $1.lastActivityAt }
        return latest.flatMap { byID[$0.repoID] } ?? repos.first
    }
}
