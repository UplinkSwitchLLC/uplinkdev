import Foundation

public enum WorkspaceSetupGateway {
    struct Plan {
        var configuration: GatewayConfiguration
        var keys: [(provider: GatewayProviderID, reference: String, value: String)] = []
        var lines: [String] = []
        var refused: [WorkspaceSetupReport.Refusal] = []
        var dropKeys: [String] = []
    }

    static func plan(_ wanted: WorkspaceSetup.Gateway, over stored: GatewayConfiguration) -> Plan {
        var plan = Plan(configuration: stored)
        if let enabled = wanted.enabled, enabled != stored.isEnabled {
            plan.configuration.isEnabled = enabled
            plan.lines.append(enabled ? "Switched on" : "Switched off")
        }
        if let port = wanted.port, port != stored.port {
            plan.configuration.port = port
            plan.lines.append("Port \(stored.port) moved to \(port)")
        }
        for entry in wanted.providers ?? [] {
            place(entry, into: &plan)
        }
        for alias in wanted.aliases ?? [] {
            let name = alias.alias.trimmingCharacters(in: .whitespaces)
            if let index = plan.configuration.aliases.firstIndex(where: { $0.alias == name }) {
                guard plan.configuration.aliases[index] != alias else { continue }
                plan.configuration.aliases[index] = alias
                plan.lines.append("Alias \(name) written")
            } else {
                plan.configuration.aliases.append(alias)
                plan.lines.append("Alias \(name) added")
            }
        }
        for raw in wanted.removeProviders ?? [] {
            let id = GatewayProviderID(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let gone = plan.configuration.provider(id) else { continue }
            let routing = plan.configuration.aliases.filter { $0.targets.contains { $0.provider == id } }.map(\.alias)
            guard routing.isEmpty else {
                plan.refused.append(.init(
                    path: raw,
                    reason: "the gateway provider is still routed to by " + ProseList.joined(routing.sorted())
                        + ", which the file does not replace"
                ))
                continue
            }
            plan.configuration.providers.removeAll { $0.id == id }
            if let reference = gone.apiKeyRef, !plan.configuration.providers.contains(where: { $0.apiKeyRef == reference }) {
                plan.dropKeys.append(reference)
            }
            plan.lines.append("Provider \(id.rawValue) removed")
        }
        return plan
    }

    private static func place(_ entry: WorkspaceSetup.Provider, into plan: inout Plan) {
        let id = entry.providerID
        let existing = plan.configuration.provider(id)
        guard let wire = entry.wire ?? existing?.wire else {
            plan.refused.append(.init(path: id.rawValue, reason: "a new gateway provider needs a protocol"))
            return
        }
        var provider = existing ?? GatewayProvider(
            id: id, displayName: "", wire: wire, baseURL: entry.baseURL ?? wire.defaultBaseURL
        )
        provider.wire = wire
        if let name = entry.name { provider.displayName = name }
        if let base = entry.baseURL { provider.baseURL = base }
        if let style = entry.authStyle { provider.authStyle = style }
        if let headers = entry.headers {
            provider.headers = headers.keys.sorted().map { GatewayHeader(name: $0, value: headers[$0] ?? "") }
        }
        if let discovers = entry.discoversModels { provider.discoversModels = discovers }
        if let models = entry.models { provider.models = models }
        if let enabled = entry.enabled { provider.isEnabled = enabled }
        if let reference = entry.keyReference { provider.apiKeyRef = reference }
        if let file = entry.keyFile {
            switch WorkspaceSetupKeyFile.read(at: file) {
            case .failure(let refusal):
                plan.refused.append(.init(path: id.rawValue, reason: refusal.reason))
                return
            case .success(let value):
                let reference = provider.apiKeyRef ?? GatewaySecrets.reference(for: id)
                provider.apiKeyRef = reference
                plan.keys.append((id, reference, value))
            }
        }
        if let index = plan.configuration.providers.firstIndex(where: { $0.id == id }) {
            guard plan.configuration.providers[index] != provider else { return }
            plan.configuration.providers[index] = provider
            plan.lines.append("Provider \(id.rawValue) updated")
        } else {
            plan.configuration.providers.append(provider)
            plan.lines.append("Provider \(id.rawValue) added")
        }
    }

    static func save(
        _ wanted: WorkspaceSetup.Gateway?, store: Store, environment: WorkspaceSetupEnvironment,
        report: inout WorkspaceSetupReport
    ) async throws {
        guard let wanted else { return }
        let original = await GatewayConfiguration.load(from: store)
        let plan = plan(wanted, over: original)
        let problems = plan.configuration.problems
        guard problems.isEmpty else {
            report.refused.append(.init(
                path: "gateway",
                reason: "nothing in it was written: " + problems.map(\.sentence).joined(separator: " ")
            ))
            return
        }
        report.refused += plan.refused
        report.gateway += plan.lines
        var stored = [(reference: String, previous: String?)]()
        for key in plan.keys {
            let previous = environment.secrets.read(key.reference)
            if previous == key.value {
                report.gatewayRemarks.append("Key of \(key.provider.rawValue) unchanged (\(key.reference))")
            } else {
                try environment.secrets.write(key.reference, key.value)
                stored.append((key.reference, previous))
                report.gateway.append("Key of \(key.provider.rawValue) stored (\(key.reference))")
            }
        }
        var configuration = plan.configuration
        let named = Set((wanted.providers ?? []).map(\.providerID))
        for provider in configuration.providers where named.contains(provider.id) {
            switch await discover(provider, in: &configuration, environment: environment) {
            case .read(let line)?: report.gateway.append(line)
            case .unread(let line)?: report.gatewayRemarks.append(line)
            case nil: break
            }
        }
        for provider in configuration.providers where named.contains(provider.id) {
            if let remark = remark(on: provider, environment: environment) { report.gatewayRemarks.append(remark) }
        }
        do {
            if configuration != original { try await environment.saveGateway(configuration, store) }
        } catch {
            for key in stored.reversed() {
                if let previous = key.previous {
                    try? environment.secrets.write(key.reference, previous)
                } else {
                    try? environment.secrets.delete(key.reference)
                }
            }
            throw error
        }
        for reference in plan.dropKeys {
            do {
                try environment.secrets.delete(reference)
                report.gateway.append("Key \(reference) removed with its last provider")
            } catch {
                report.refused.append(.init(
                    path: reference,
                    reason: "the provider was removed, but its key could not be deleted: \(error.readableMessage)"
                ))
            }
        }
    }

    static func remark(on provider: GatewayProvider, environment: WorkspaceSetupEnvironment) -> String? {
        guard environment.discover == nil, provider.discoversModels else { return nil }
        return "Models of \(provider.id.rawValue) are read when UplinkDev next starts, or from Settings"
    }

    enum Discovery: Equatable {
        case read(String)
        case unread(String)
    }

    static func discover(
        _ provider: GatewayProvider, in configuration: inout GatewayConfiguration, environment: WorkspaceSetupEnvironment
    ) async -> Discovery? {
        guard let discover = environment.discover, provider.isEnabled, provider.discoversModels else { return nil }
        let key = provider.apiKeyRef.flatMap(environment.secrets.read)
        guard key != nil || provider.authStyle == .none else {
            return .unread("Models of \(provider.id.rawValue) not read: no key is held under \(provider.apiKeyRef ?? "its reference")")
        }
        do {
            let names = try await discover(provider, key)
            guard let index = configuration.providers.firstIndex(where: { $0.id == provider.id }),
                  configuration.providers[index].discovered != names
            else { return nil }
            configuration.providers[index].discovered = names
            return .read("Models of \(provider.id.rawValue) read: \(names.count)")
        } catch let refusal as GatewayModelDiscoveryError {
            return .unread("Models of \(provider.id.rawValue) not read: " + GatewaySecretRedaction.redact(refusal.readableMessage, keeping: key))
        } catch {
            return .unread("Models of \(provider.id.rawValue) not read: " + GatewaySecretRedaction.redact(error.readableMessage, keeping: key))
        }
    }
}
