import Core
import Observation
import SwiftUI

struct HandoffSheetRequest: Identifiable, Equatable {
    enum Chat: Equatable {
        case chat(SessionID)
        case activeChat(WorkspaceID)
    }

    var chat: Chat
    var id: String {
        switch chat {
        case .chat(let session): "chat.\(session.rawValue)"
        case .activeChat(let workspace): "workspace.\(workspace.rawValue)"
        }
    }
}

@MainActor
@Observable
final class HandoffSheetCenter {
    static let shared = HandoffSheetCenter()

    var request: HandoffSheetRequest?

    func open(chat: SessionID) {
        request = HandoffSheetRequest(chat: .chat(chat))
    }

    func openActiveChat(of workspace: WorkspaceID) {
        request = HandoffSheetRequest(chat: .activeChat(workspace))
    }

    func request(for transcript: TranscriptModel, in model: WorkspaceModel) -> HandoffSheetRequest? {
        guard let request else { return nil }
        switch request.chat {
        case .chat(let session) where session == transcript.session.id:
            return request
        case .activeChat(let workspace) where workspace == model.workspace.id && model.activeTranscript === transcript:
            return request
        default:
            return nil
        }
    }

    func binding(for transcript: TranscriptModel, in model: WorkspaceModel) -> Binding<HandoffSheetRequest?> {
        Binding(
            get: { self.request(for: transcript, in: model) },
            set: { if $0 == nil { self.request = nil } }
        )
    }
}

extension EnvironmentValues {
    @Entry var handoffChat: SessionID?
}
