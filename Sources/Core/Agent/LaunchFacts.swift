import Foundation

public struct LaunchGatewayFacts: Equatable, Sendable {
    public var isRunning: Bool
    public var names: [String]

    public init(isRunning: Bool, names: [String] = []) {
        self.isRunning = isRunning
        self.names = names
    }
}

public struct LaunchAccountFacts: Equatable, Sendable {
    public var projectAccount: String?
    public var members: Set<AgentAccountID>
    public var names: [AgentAccountID: String]
    public var poolPicks: Bool

    public init(
        projectAccount: String? = nil,
        members: Set<AgentAccountID> = [],
        names: [AgentAccountID: String] = [:],
        poolPicks: Bool = false
    ) {
        self.projectAccount = projectAccount
        self.members = members
        self.names = names
        self.poolPicks = poolPicks
    }
}

public struct LaunchFacts: Equatable, Sendable {
    public var installed: Set<AgentKind>?
    public var models: [AgentKind: [AgentModel]]
    public var gateway: LaunchGatewayFacts?
    public var branches: Set<String>?
    public var hub: MCPHub
    public var discovered: [SlashCommand]
    public var accounts: LaunchAccountFacts
    public var allowance: WorkspaceStartAllowance
    public var started: Int

    public init(
        installed: Set<AgentKind>? = nil,
        models: [AgentKind: [AgentModel]] = [:],
        gateway: LaunchGatewayFacts? = nil,
        branches: Set<String>? = nil,
        hub: MCPHub = MCPHub(),
        discovered: [SlashCommand] = [],
        accounts: LaunchAccountFacts = LaunchAccountFacts(),
        allowance: WorkspaceStartAllowance = .unlimited,
        started: Int = 0
    ) {
        self.installed = installed
        self.models = models
        self.gateway = gateway
        self.branches = branches
        self.hub = hub
        self.discovered = discovered
        self.accounts = accounts
        self.allowance = allowance
        self.started = started
    }
}
