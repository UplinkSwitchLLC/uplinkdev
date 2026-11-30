import Foundation

public struct WorkspaceSetupEnvironment: Sendable {
    public typealias Discover = @Sendable (GatewayProvider, String?) async throws -> [String]
    public typealias SaveGateway = @Sendable (GatewayConfiguration, Store) async throws -> Void

    public var secrets: GatewaySecrets
    public var userHome: URL
    public var holdsSignIn: @Sendable (String) -> Bool
    public var discover: Discover?
    public var saveGateway: SaveGateway

    public static let storeGateway: SaveGateway = { configuration, store in try await configuration.save(to: store) }

    public init(
        secrets: GatewaySecrets,
        userHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        holdsSignIn: @escaping @Sendable (String) -> Bool = { _ in false },
        discover: Discover? = nil,
        saveGateway: @escaping SaveGateway = WorkspaceSetupEnvironment.storeGateway
    ) {
        self.secrets = secrets
        self.userHome = userHome
        self.holdsSignIn = holdsSignIn
        self.discover = discover
        self.saveGateway = saveGateway
    }

    public static func live(upstream: any GatewayUpstream = URLSessionUpstream()) -> WorkspaceSetupEnvironment {
        WorkspaceSetupEnvironment(
            secrets: .keychain(),
            holdsSignIn: ClaudeSignInPresence.keychainHolds,
            discover: { provider, key in
                try await GatewayModelDiscovery.fetch(provider, apiKey: key, upstream: upstream).map(\.model)
            }
        )
    }

    public static func offline(_ secrets: GatewaySecrets = .inMemory(), userHome: URL) -> WorkspaceSetupEnvironment {
        WorkspaceSetupEnvironment(secrets: secrets, userHome: userHome)
    }

    public var defaultClaudeHome: AgentAccountHome? {
        AgentAccountHome.defaultHome(for: .claudeCode, home: userHome)
    }

    public var defaultClaudeEmail: String? {
        guard let home = defaultClaudeHome else { return nil }
        return WorkspaceSetupAccounts.email(in: home.identityPath)
    }
}
