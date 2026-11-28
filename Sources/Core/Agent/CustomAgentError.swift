import Foundation

public enum CustomAgentError: Error, Equatable, Sendable, LocalizedError {
    case notRegistered(model: String)

    public var errorDescription: String? {
        switch self {
        case .notRegistered(let model):
            let agent = CustomAgentModel.parse(model)?.agent.rawValue ?? model
            return "No custom agent is registered as \(agent). Add it again in Settings, Agents, Custom agents."
        }
    }
}
