import Foundation

extension WorkspaceSetupSummary {
    static func accountLines(store: Store, environment: WorkspaceSetupEnvironment) async throws -> [String] {
        let rows = try await store.agentAccounts().filter { $0.provider == .claudeCode && !$0.isDefault }
        let owners = try await store.profileAccounts()
        let profiles = try await store.profiles()
        var lines = ["Claude accounts: \(rows.count + 1)"]
        if let home = environment.defaultClaudeHome {
            lines.append("  " + line(label: WorkspaceSetup.defaultMemberName, home: home, kind: "this Mac's own", environment: environment))
        }
        for row in rows {
            let home = AgentAccountHome(row)
            let kind = AgentAccountLink.isLinked(home, support: AgentAccountHomes.support(ofDatabase: store.path)) ? "linked" : "owned"
            let profile = profiles.first { $0.id == owners.owner(of: home) }?.name ?? "Unified"
            lines.append("  " + line(label: row.label, home: home, kind: kind + ", " + profile, environment: environment))
        }
        return lines
    }

    private static func line(
        label: String, home: AgentAccountHome, kind: String, environment: WorkspaceSetupEnvironment
    ) -> String {
        let email = WorkspaceSetupAccounts.email(in: home.identityPath) ?? "no email"
        let standing = ClaudeSignInPresence.standing(of: home, holds: environment.holdsSignIn)
        return "\(label): \(email), \(home.directory.path) (\(kind), \(standing))"
    }

    static func poolLines(store: Store) async throws -> [String] {
        let pool = await ClaudeAccountPool.load(from: store)
        let rows = try await store.agentAccounts()
        let profiles = try await store.profiles()
        let name = { (id: AgentAccountID) in
            AgentAccountHome.isDefaultID(id) ? WorkspaceSetup.defaultMemberName : rows.first { $0.id == id }?.label ?? id.rawValue + " (gone)"
        }
        var lines = ["Claude account pool: auto-pick \(pool.autoPick ? "on" : "off"), rotation \(pool.rotation.rawValue)"]
        for membership in pool.members {
            let profile = profiles.first { $0.id == membership.profile }?.name ?? membership.profile.rawValue
            lines.append("  \(profile): " + membership.accounts.map(name).joined(separator: ", "))
        }
        if pool.members.isEmpty { lines.append("  No members") }
        return lines
    }

    static func gatewayLines(store: Store, environment: WorkspaceSetupEnvironment) async -> [String] {
        let configuration = await GatewayConfiguration.load(from: store)
        let state = configuration.isEnabled ? "on" : "off"
        var lines = [
            "Gateway: \(state), port \(configuration.port), \(Counted.of(configuration.providers.count, "provider")), "
                + Counted.of(configuration.aliases.count, "alias", plural: "aliases"),
        ]
        for provider in configuration.providers {
            let key = environment.secrets.has(provider.apiKeyRef) ? "key held" : "no key held"
            let count = provider.modelNames.count
            let models = count == 0 && provider.discoversModels ? "models not read yet" : Counted.of(count, "model")
            let off = provider.isEnabled ? "" : ", off"
            lines.append("  \(provider.id.rawValue): \(provider.wire.rawValue), \(provider.trimmedBase), \(key), \(models)\(off)")
        }
        return lines
    }
}
