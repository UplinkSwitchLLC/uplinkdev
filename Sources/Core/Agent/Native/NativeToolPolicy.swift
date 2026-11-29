import Foundation

public enum NativeToolPolicy {
    public enum Verdict: Sendable, Hashable {
        case run
        case ask
        case refuse(String)
    }

    public static func verdict(for kind: NativeToolKind, mode: PermissionMode) -> Verdict {
        if kind.isReadOnly { return .run }
        switch mode {
        case .bypassPermissions:
            return .run
        case .acceptEdits:
            return kind.editsFiles ? .run : .ask
        case .auto, .autoReview:
            return .ask
        case .plan:
            if case .bridge = kind { return .ask }
            if kind.reachesTheWeb { return .ask }
            return .refuse(planRefusal(kind))
        }
    }

    public static func planRefusal(_ kind: NativeToolKind) -> String {
        "This chat is in plan mode, so \(kind.modelName) was not run: plan mode reads and proposes, it does not "
            + "change files or run commands. Finish the plan and say what you would change; the owner switches "
            + "the mode when they want it done."
    }

    public static let unknownTool = "There is no tool by that name. Use one of the tools listed in this request."

    public static let invalidArguments = "The arguments of this call are not a JSON object, so it was not run. "
        + "If the reply was cut off by its output limit, make the call again with less in it."
}
