import Foundation

public enum WorkspaceModelCheck {
    public enum Outcome: Sendable, Equatable {
        case listed(AgentModel)
        case unlisted(String, note: String)
        case refused(String)
        case noneAvailable
    }

    public static func check(requested: String?, on agent: AgentKind, listed: [AgentModel]) -> Outcome {
        if let chosen = AgentModel.selection(requested: requested, from: listed) { return .listed(chosen) }
        guard let requested else { return .noneAvailable }
        if AgentModelMemory.listedOnRequest.contains(agent) {
            return .unlisted(requested, note: unlistedNote(requested, on: agent))
        }
        return .refused(refusal(requested, on: agent, available: listed.filter { !$0.hidden }.map(\.id)))
    }

    public static func unlistedNote(_ model: String, on agent: AgentKind) -> String {
        "\(agent.label) lists its models only when asked, and UplinkDev has not seen '\(model)' in that list, "
            + "so it was passed through as written. If the agent cannot run it, its first turn will fail and say so."
    }

    public static func refusal(_ model: String, on agent: AgentKind, available: [String]) -> String {
        let choices = available.isEmpty ? "none were reported" : available.joined(separator: ", ")
        return "The model '\(model)' is not available for \(agent.label). Available models: \(choices)."
    }
}
