import Foundation

public enum ModelSectionTag {
    public static func tag(
        _ id: String,
        in section: AgentKind,
        running: AgentKind,
        models: [AgentKind: [AgentModel]]
    ) -> String {
        tag(id, in: section, running: running, lookup: ModelLookup(models))
    }

    public static func tag(_ id: String, in section: AgentKind, running: AgentKind, lookup: ModelLookup) -> String {
        guard DefaultBackend.kind(ofModel: id, running: running, lookup: lookup) != section else { return id }
        return "\(section.rawValue):\(id)"
    }

    public static func choice(
        _ tag: String,
        running: AgentKind,
        models: [AgentKind: [AgentModel]]
    ) -> (kind: AgentKind, model: String) {
        choice(tag, running: running, lookup: ModelLookup(models))
    }

    public static func choice(_ tag: String, running: AgentKind, lookup: ModelLookup) -> (kind: AgentKind, model: String) {
        (
            DefaultBackend.kind(ofModel: tag, running: running, lookup: lookup),
            ModelIdentifier.resolve(tag, lookup: lookup).model
        )
    }
}
