import Foundation

public enum ACPModelSelection: Sendable, Hashable {
    case configOption
    case launchFlag
    case none
}

public enum ACPModeVocabulary: Sendable, Hashable {
    case none
    case antigravity
    case openCode
}

public struct ACPDialect: Sendable, Hashable {
    public let kind: AgentKind
    public let subcommand: [String]
    public let transport: [String]
    public let approveEverything: [String]
    public let modelFlag: String?
    public let effortFlag: String?
    public let quietEnvironment: [String: String]
    public let effortOption: String?
    public let wrapsConfigValues: Bool
    public let sendsSessionMeta: Bool
    public let modes: ACPModeVocabulary
    public let modelSelection: ACPModelSelection
    public let inlineConfigurationVariable: String?
    public let inlinePermissions: Bool
    public let agent: CustomAgent?

    public init(
        kind: AgentKind,
        subcommand: [String] = [],
        transport: [String] = [],
        approveEverything: [String] = [],
        modelFlag: String? = nil,
        effortFlag: String? = nil,
        quietEnvironment: [String: String] = [:],
        effortOption: String? = nil,
        wrapsConfigValues: Bool = false,
        sendsSessionMeta: Bool = false,
        modes: ACPModeVocabulary = .none,
        modelSelection: ACPModelSelection = .configOption,
        inlineConfigurationVariable: String? = nil,
        inlinePermissions: Bool = false,
        agent: CustomAgent? = nil
    ) {
        self.kind = kind
        self.subcommand = subcommand
        self.transport = transport
        self.approveEverything = approveEverything
        self.modelFlag = modelFlag
        self.effortFlag = effortFlag
        self.quietEnvironment = quietEnvironment
        self.effortOption = effortOption
        self.wrapsConfigValues = wrapsConfigValues
        self.sendsSessionMeta = sendsSessionMeta
        self.modes = modes
        self.modelSelection = modelSelection
        self.inlineConfigurationVariable = inlineConfigurationVariable
        self.inlinePermissions = inlinePermissions
        self.agent = agent
    }

    public static let grok = ACPDialect(
        kind: .grok,
        subcommand: ["agent"],
        transport: ["--no-leader", "stdio"],
        approveEverything: ["--always-approve"],
        modelFlag: "--model",
        effortFlag: "--reasoning-effort",
        quietEnvironment: ["GROK_DISABLE_AUTOUPDATER": "1"],
        effortOption: "reasoning_effort",
        wrapsConfigValues: true,
        sendsSessionMeta: true
    )

    public static func speaking(_ kind: AgentKind) -> ACPDialect? {
        [grok, antigravity, kilo, openCode].first { $0.kind == kind }
    }

    public static let antigravity = ACPDialect(
        kind: .antigravity,
        subcommand: ["acp"],
        approveEverything: ["--dangerously-skip-permissions"],
        quietEnvironment: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"],
        modes: .antigravity
    )

    public static let kilo = ACPDialect(
        kind: .kilo,
        subcommand: ["acp"],
        modes: .openCode,
        inlineConfigurationVariable: "KILO_CONFIG_CONTENT",
        inlinePermissions: true
    )

    public static let openCode = ACPDialect(
        kind: .openCode,
        subcommand: ["acp"],
        modes: .openCode,
        inlineConfigurationVariable: "OPENCODE_CONFIG_CONTENT",
        inlinePermissions: true
    )

    public static let unregistered = ACPDialect(kind: .custom, modelSelection: .none)

    public static func custom(_ agent: CustomAgent) -> ACPDialect {
        let selection: ACPModelSelection
        var flag: String?
        switch agent.modelMechanism {
        case .none: selection = .none
        case .configOption: selection = .configOption
        case .flag(let name):
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            flag = trimmed.isEmpty ? nil : trimmed
            selection = flag == nil ? .none : .launchFlag
        }
        return ACPDialect(
            kind: .custom,
            subcommand: agent.arguments,
            approveEverything: agent.approveEverythingArguments,
            modelFlag: flag,
            modelSelection: selection,
            inlineConfigurationVariable: CustomAgent.named(agent.gatewayVariable),
            agent: agent
        )
    }

    public var name: String { agent?.name ?? kind.label }

    public var setsMode: Bool { modes != .none }

    public var answersAsksWhenBypassing: Bool { approveEverything.isEmpty }

    public func executable(override: String?) -> String {
        agent?.launchExecutable ?? AgentCatalog.executable(for: kind, override: override)
    }

    public func wireModel(fromSessionModel raw: String) -> String {
        let resolved = ModelIdentifier.resolve(raw).model
        return kind == .custom ? CustomAgentModel.wireModel(resolved) : resolved
    }

    public func environment(
        for gateway: GatewayLaunch?,
        permissionMode: PermissionMode? = nil,
        asksEveryCall: Bool = false,
        secrets: GatewaySecrets? = nil
    ) -> [String: String] {
        var values: [String: String] = [:]
        if let agent {
            values = agent.launchEnvironment(secrets: secrets ?? .keychain())
                .merging(agent.gatewayEnvironment(for: gateway)) { _, gateway in gateway }
        }
        let permission = inlinePermissions
            ? permissionMode.flatMap { ACPInlineConfiguration.permission(for: $0, asksEveryCall: asksEveryCall) }
            : nil
        if let variable = inlineConfigurationVariable,
           let content = ACPInlineConfiguration.content(gateway: gateway, permission: permission) {
            values[variable] = content
        }
        return values
    }

    public func model(for gateway: GatewayLaunch) -> String {
        inlineConfigurationVariable == nil ? gateway.model : gateway.inlineModel
    }

    public func arguments(model: String, effort: String, alwaysApprove: Bool) -> [String] {
        var arguments = subcommand
        if alwaysApprove { arguments += approveEverything }
        if let modelFlag, !model.isEmpty { arguments += [modelFlag, model] }
        if let effortFlag, !effort.isEmpty { arguments += [effortFlag, effort] }
        return arguments + transport
    }

    public func configValue(_ value: String) -> JSONValue {
        wrapsConfigValues ? .object(["value": .string(value)]) : .string(value)
    }

    public func mode(for permissionMode: PermissionMode, asksEveryCall: Bool) -> String? {
        switch modes {
        case .none:
            return nil
        case .antigravity:
            if asksEveryCall { return "default" }
            return switch permissionMode {
            case .acceptEdits: "accept-edits"
            case .auto, .autoReview, .bypassPermissions: "auto"
            case .plan: "plan"
            }
        case .openCode:
            return !asksEveryCall && permissionMode == .plan ? "plan" : "code"
        }
    }
}
