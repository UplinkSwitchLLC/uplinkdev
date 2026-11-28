import Foundation
import Core

extension AppModel {
    func queueEffects(on store: Store) -> QueueLiveEffects {
        let start: WorkspaceStarting = { [weak self] order, project, identity, origin in
            guard let self else { throw AppNotReady.stillStartingUp }
            return try await self.startWorkspaceForBridge(order, in: project, from: identity, origin: origin)
        }
        return QueueLiveEffects(
            store: store,
            start: QueueLiveEffects.launching(start, store: store),
            wake: { [weak self] chat in
                guard let self, let session = try? await store.session(id: chat) else { return }
                await self.wake([session])
            },
            stop: { [weak self] chat in
                await self?.stopQueuedChat(chat, store: store)
            },
            notify: { [weak self] notice in
                await self?.showQueueNotice(notice)
            },
            reviews: AppModel.reviewPass
        )
    }

    private func stopQueuedChat(_ chat: SessionID, store: Store) async {
        guard let session = try? await store.session(id: chat),
              let workspace = workspaces.first(where: { $0.id == session.workspaceID })
        else { return }
        model(for: workspace).transcript(for: session).stop()
    }

    private func showQueueNotice(_ notice: QueueNotice) async {
        guard let id = notice.workspaceID, let workspace = workspaces.first(where: { $0.id == id }) else {
            self.notice = Notice(message: notice.sentence, tone: notice.kind == .succeeded ? .information : .warning)
            return
        }
        NotificationService.shared.queued(notice, workspace: workspace)
    }
}
