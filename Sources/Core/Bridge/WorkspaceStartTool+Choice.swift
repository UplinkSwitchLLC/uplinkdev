import Foundation

extension WorkspaceStartTool {
    struct ChoiceRefusal: Error, Equatable {
        let sentence: String
    }

    func choice(
        in request: MCPRequest, agent: AgentKind?, as identity: BridgeIdentity, store: Store
    ) async -> Result<WorkspaceStartChoice, ChoiceRefusal> {
        var permission: PermissionMode?
        if let raw = filled(request.param("permission_mode")) {
            guard let mode = PermissionMode(rawValue: raw) else {
                return .failure(ChoiceRefusal(sentence:
                    "'\(WorkspaceMessage.oneLine(raw))' is not a permission mode. Use one of "
                        + PermissionMode.allCases.map(\.rawValue).joined(separator: ", ") + "."
                ))
            }
            permission = mode
        }
        let explicit = WorkspaceStartChoice(
            agent: agent, model: filled(request.param("model")), effort: filled(request.param("effort")),
            permissionMode: permission
        )
        var preset: ModelPreset?
        if let name = filled(request.param("preset")) {
            switch WorkspaceStartPreset.find(name, in: await ModelPresetList.load(from: store)) {
            case .failure(let trouble): return .failure(ChoiceRefusal(sentence: trouble.sentence))
            case .success(let found): preset = found
            }
        }
        let chosen = WorkspaceStartPreset.apply(preset, to: explicit)
        guard let mode = chosen.permissionMode else { return .success(chosen) }
        do {
            let authority = try await ChildPermissionCeiling.authority(of: identity, store: store)
            let caller = try await callerAgent(identity, store: store)
            let runner = chosen.agent ?? caller ?? .claudeCode
            if let refusal = ChildPermissionCeiling.refusal(mode, on: runner, under: authority) {
                return .failure(ChoiceRefusal(sentence: refusal))
            }
        } catch {
            return .failure(ChoiceRefusal(sentence:
                "UplinkDev could not read this chat's permission mode: \(error.readableMessage)"
            ))
        }
        return .success(chosen)
    }

    private func callerAgent(_ identity: BridgeIdentity, store: Store) async throws -> AgentKind? {
        guard let sessionID = identity.sessionID else { return nil }
        return try await store.session(id: sessionID)?.agentKind
    }
}
