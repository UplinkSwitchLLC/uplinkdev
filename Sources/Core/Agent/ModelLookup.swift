import Foundation

public struct ModelLookup: Sendable {
    public let models: [AgentKind: [AgentModel]]
    private let ids: [AgentKind: Set<String>]
    private let byID: [AgentKind: [String: String]]
    private let byName: [AgentKind: [String: String]]

    public init(_ models: [AgentKind: [AgentModel]] = [:]) {
        self.models = models
        ids = models.mapValues { Set($0.map(\.id)) }
        byID = models.mapValues { Self.firstOfEach($0.map { (ModelIdentifier.normalised($0.id), $0.id) }) }
        byName = models.mapValues { Self.firstOfEach($0.map { (ModelIdentifier.normalised($0.displayName), $0.id) }) }
    }

    public func model(named value: String, on kind: AgentKind) -> String? {
        let wanted = ModelIdentifier.normalised(value)
        guard !wanted.isEmpty else { return nil }
        return byID[kind]?[wanted] ?? byName[kind]?[wanted]
    }

    public func offers(_ id: String, on kind: AgentKind) -> Bool {
        ids[kind]?.contains(id) == true
    }

    private static func firstOfEach(_ pairs: [(String, String)]) -> [String: String] {
        Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }
}
