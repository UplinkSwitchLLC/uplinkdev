import Foundation

public struct CustomAgentModel: Equatable, Hashable, Sendable {
    public static let separator = "::"

    public var agent: CustomAgentID
    public var model: String

    public init(agent: CustomAgentID, model: String = "") {
        self.agent = agent
        self.model = model
    }

    public var usesDefaultModel: Bool { model.isEmpty }

    public var gatewayName: String? { GatewayModelName.name(in: model) }

    public static func parse(_ raw: String) -> CustomAgentModel? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: separator) else { return nil }
        let agent = String(trimmed[..<range.lowerBound])
        guard !agent.isEmpty else { return nil }
        return CustomAgentModel(
            agent: CustomAgentID(agent),
            model: String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        )
    }

    public static func format(_ agent: CustomAgentID, model: String = "") -> String {
        agent.rawValue + separator + model
    }

    public var formatted: String { Self.format(agent, model: model) }

    public static func wireModel(_ raw: String) -> String {
        parse(raw)?.model ?? raw
    }

    public static func gatewaySession(_ session: Session) -> Session? {
        guard session.agentKind == .custom, let parsed = parse(session.model),
              let name = parsed.gatewayName else { return nil }
        var routed = session
        routed.model = GatewayModelName.model(for: name)
        return routed
    }
}
