import Foundation

public enum ChatRest: Sendable, Equatable {
    case busy
    case waitingOnOwner
    case atRest
    case failed(String)
    case stoppedByOwner
    case gone
    case messageCancelled

    public var isBusy: Bool { self == .busy || self == .waitingOnOwner }

    public static func read(
        _ chatID: SessionID, after marker: Int?, delivery: DeliveryID?, needsResult: Bool, store: Store
    ) async -> ChatRest {
        do {
            guard let chat = try await store.session(id: chatID), chat.archivedAt == nil,
                  let workspaceID = chat.workspaceID,
                  let workspace = try await store.workspace(id: workspaceID), workspace.state != .archived
            else { return .gone }
            if workspace.setupState == .running { return .busy }
            if !Delivery.messages(in: try await store.pendingDeliveries(sessionID: chatID)).isEmpty { return .busy }
            if chat.state == .waiting { return .waitingOnOwner }
            if let decision = await DecisionBook.holdsChat(chatID, in: store) {
                return decision.isOpen ? .waitingOnOwner : .busy
            }
            if chat.state == .running { return .busy }
            guard needsResult else { return .atRest }
            let ended = try await store.latestMessage(sessionID: chatID, kind: .result)
                .flatMap { $0.seq > (marker ?? -1) ? $0 : nil }
            guard let ended else {
                if let delivery {
                    guard let sent = try await store.delivery(id: delivery) else { return .messageCancelled }
                    if sent.state != .accepted { return .busy }
                }
                switch chat.state {
                case .failed: return .failed("its turn failed before it finished")
                case .cancelled: return .stoppedByOwner
                case .idle, .running, .waiting: return .busy
                }
            }
            if chat.state == .cancelled { return .stoppedByOwner }
            guard case .result(let result)? = AgentEvent.decode(line: String(decoding: ended.payload, as: UTF8.self)),
                  result.isError || chat.state == .failed
            else { return .atRest }
            let summary = result.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(summary.isEmpty ? result.subtype : String(summary.prefix(WorkspaceDoneNotice.maximumExcerpt)))
        } catch {
            return .busy
        }
    }
}
