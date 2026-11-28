import Foundation

public struct WorkspaceStartChoice: Sendable, Equatable {
    public var agent: AgentKind?
    public var model: String?
    public var effort: String?
    public var permissionMode: PermissionMode?
    public var note: String?
    public var preset: ModelPresetID?

    public init(
        agent: AgentKind? = nil, model: String? = nil, effort: String? = nil,
        permissionMode: PermissionMode? = nil, note: String? = nil, preset: ModelPresetID? = nil
    ) {
        self.preset = preset
        self.agent = agent
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.note = note
    }
}

public enum WorkspaceStartPreset {
    public static func find(_ name: String, in list: ModelPresetList) -> Result<ModelPreset, WorkspaceStartPresetTrouble> {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = list.presets.filter { $0.name == wanted }
        if exact.count == 1, let only = exact.first { return .success(only) }
        let folded = list.presets.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
        if folded.count == 1, let only = folded.first { return .success(only) }
        if folded.count > 1 { return .failure(.ambiguous(wanted)) }
        return .failure(.unknown(wanted, known: list.presets.map(\.name)))
    }

    public static func apply(_ preset: ModelPreset?, to explicit: WorkspaceStartChoice) -> WorkspaceStartChoice {
        guard let preset else { return explicit }
        let agent = explicit.agent ?? preset.backend
        let sameHarness = agent == preset.backend
        var note: String?
        if !sameHarness, explicit.model == nil || explicit.effort == nil {
            note = "The preset '\(preset.name)' is for \(preset.backend.label), so its model and effort were "
                + "not used with \(agent.label)."
        }
        return WorkspaceStartChoice(
            agent: agent,
            model: explicit.model ?? (sameHarness ? preset.model : nil),
            effort: explicit.effort ?? (sameHarness ? preset.effort : nil),
            permissionMode: explicit.permissionMode ?? preset.permissionMode,
            note: note,
            preset: preset.id
        )
    }
}

public enum WorkspaceStartPresetTrouble: Error, Sendable, Equatable {
    case ambiguous(String)
    case unknown(String, known: [String])

    public var sentence: String {
        switch self {
        case .ambiguous(let name):
            "More than one saved preset is called '\(WorkspaceMessage.oneLine(name))'. Name the model and agent instead."
        case .unknown(let name, let known):
            known.isEmpty
                ? "There is no saved preset called '\(WorkspaceMessage.oneLine(name))', and the owner has saved none. "
                    + "Name the agent and model instead."
                : "There is no saved preset called '\(WorkspaceMessage.oneLine(name))'. The saved ones are: "
                    + known.map { "'\(WorkspaceMessage.oneLine($0))'" }.joined(separator: ", ") + "."
        }
    }
}
