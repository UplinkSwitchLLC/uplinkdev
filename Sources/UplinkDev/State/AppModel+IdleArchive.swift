import Core
import Foundation

extension AppModel {
    func startIdleArchive() {
        idleArchiveTask?.cancel()
        idleArchiveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            while !Task.isCancelled {
                guard let self else { return }
                _ = await self.archiveIdleWorkspaces()
                try? await Task.sleep(for: .seconds(IdleArchive.sweepInterval))
            }
        }
    }

    var workspacesOnScreen: Set<WorkspaceID> {
        Set([selection.workspaceID].compactMap { $0 })
    }

    func idleArchivePreview(under policy: IdleArchive) async -> [IdleArchive.Row] {
        guard let store else { return [] }
        return (try? await policy.preview(store: store, onScreen: workspacesOnScreen)) ?? []
    }

    func archiveIdleWorkspaces() async -> IdleArchiveSweep {
        guard let store else { return IdleArchiveSweep(archived: [], refused: []) }
        let policy = await IdleArchive.load(from: store)
        var archived: [String] = []
        var refused: [String] = []
        for row in await idleArchivePreview(under: policy) where row.verdict == .archive {
            guard !Task.isCancelled, !isArchiving(row.workspace.id),
                  await IdleArchive.load(from: store) == policy,
                  let current = workspaces.first(where: { $0.id == row.workspace.id }),
                  policy.verdict(
                    for: current, facts: await IdleArchive.facts(for: current, store: store),
                    now: Date(), isOnScreen: workspacesOnScreen.contains(current.id)
                  ) == .archive
            else { continue }
            if let objection = await WorkspaceArchiveSafety.objection(to: current, excusing: nil, store: store) {
                refused.append("\(current.name): \(objection)")
                continue
            }
            let id = current.id
            let stillIdle: @MainActor () -> String? = { [weak self] in
                guard let self else { return "UplinkDev is closing." }
                if self.workspacesOnScreen.contains(id) { return "it was opened" }
                guard let live = self.workspaces.first(where: { $0.id == id }) else { return "it is gone" }
                if self.isAgentMidTurn(live) { return "an agent started working in it" }
                if live.lastActivityAt != current.lastActivityAt { return "it was used" }
                return nil
            }
            switch await archive(current, deleteBranch: false, allowsConfirmation: false, lastObjection: ArchiveLastObjection(ask: stillIdle)) {
            case .archived, .requested:
                archived.append(current.name)
                Log.archive.info("idle archive took \(current.name, privacy: .public)")
            case .refused(let reason):
                refused.append("\(current.name): \(reason)")
            }
        }
        let sweep = IdleArchiveSweep(archived: archived, refused: refused)
        if let message = sweep.notice { notice = Notice(message: message, tone: .information) }
        return sweep
    }
}

struct ArchiveLastObjection {
    let ask: @MainActor () -> String?
}
