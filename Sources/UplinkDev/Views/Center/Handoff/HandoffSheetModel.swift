import Core
import Foundation
import Observation

@MainActor
@Observable
final class HandoffSheetModel {
    let transcript: TranscriptModel
    let workspace: WorkspaceModel

    var targetKind: AgentKind?
    var modelTag = ""
    var mode = HandoffMode.verbatim
    private(set) var conversationBytes: Int?
    private(set) var diffBytes = 0
    private(set) var failure: String?
    private(set) var isWorking = false

    private var catalog: ComposerModelCatalog { .shared }

    init(transcript: TranscriptModel, workspace: WorkspaceModel) {
        self.transcript = transcript
        self.workspace = workspace
        let first = sections.first
        targetKind = first?.kind
        modelTag = first?.options.first?.id ?? ""
    }

    var sections: [ComposerModelSection] {
        let current = transcript.session.agentKind
        let offered = catalog.sections(includingCurrent: transcript.session.model, on: current)
        let kinds = BackendChange.newChatProviders(from: current, offered: offered.map(\.kind))
        return offered.filter { kinds.contains($0.kind) }
    }

    var options: [ComposerOption] {
        sections.first { $0.kind == targetKind }?.options ?? []
    }

    var chosen: (kind: AgentKind, model: String)? {
        guard targetKind != nil, !modelTag.isEmpty else { return nil }
        return catalog.choice(modelTag, current: transcript.session.agentKind)
    }

    var refusal: String? {
        HandoffPlan.refusal(
            hasSpoken: BackendChange.hasSpoken(
                rowCount: transcript.rows.count, agentSessionID: transcript.session.agentSessionID,
                isTranscriptLoaded: transcript.isLoaded
            ),
            isInteractiveTerminal: transcript.usesInteractiveTerminal,
            targets: sections.count
        )
    }

    var plan: HandoffPlan? {
        guard let conversationBytes, let chosen else { return nil }
        return HandoffPlan.make(HandoffRequest(
            target: chosen.kind, model: chosen.model, mode: mode,
            conversationBytes: conversationBytes, diffBytes: diffBytes,
            contextWindow: HandoffPlan.contextWindow(model: chosen.model, gateway: GatewayModel.shared.configuration)
        ))
    }

    func choose(kind: AgentKind) {
        targetKind = kind
        modelTag = options.first?.id ?? ""
    }

    func measure() async {
        guard let store = workspace.store else { return }
        do {
            let verbatim = try await store.verbatimHandoff(sessionID: transcript.session.id, workspacePath: transcript.cwd)
            conversationBytes = verbatim?.conversationBytes ?? 0
            diffBytes = verbatim?.diffBytes ?? 0
        } catch {
            failure = error.readableMessage
        }
    }

    func handOff(as chosenMode: HandoffMode) async -> Bool {
        guard let store = workspace.store, let chosen, !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        let session = transcript.session
        let current = ComposerControls(
            model: session.model, effort: session.effort, agentKind: session.agentKind,
            permissionMode: session.permissionMode, interactionMode: session.interactionMode
        )
        guard var controls = BackendChange.newChatControls(
            from: current, on: chosen.kind, models: catalog.models, firstOffered: chosen.model
        ) else { return false }
        controls.model = chosen.model
        controls.effort = catalog.resolvedEffort(current.effort, for: chosen.kind, model: chosen.model)
        do {
            let form = try await HandoffPlan.delivery(
                chosenMode, store: store, sessionID: session.id, workspacePath: transcript.cwd, at: Date()
            )
            ComposerSessionEditor(transcript: transcript, model: workspace).switchAgent(to: controls, delivering: form)
            return true
        } catch {
            failure = error.readableMessage
            return false
        }
    }
}
