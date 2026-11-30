import Foundation

public enum WorkspaceSetupGateway {
    struct Key: Equatable {
        var providers: [GatewayProviderID]
        var reference: String
        var value: String
        var file: WorkspaceSetupKeyFile.Identity

        var owners: String { ProseList.joined(providers.map(\.rawValue)) }
    }

    struct Plan {
        var configuration: GatewayConfiguration
        var keys: [Key] = []
        var files: [String: Result<WorkspaceSetupKeyFile.Contents, WorkspaceSetupKeyFile.Refusal>] = [:]
        var conflicts: [String] = []
        var lines: [String] = []
        var refused: [WorkspaceSetupReport.Refusal] = []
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
            plan.configuration.providers.removeAll { $0.id == gone.id }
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
            let path = WorkspaceSetupKeyFile.expanded(file)
            let read = plan.files[path] ?? WorkspaceSetupKeyFile.contents(at: path)
            plan.files[path] = read
            switch read {
            case .failure(let refusal):
                plan.refused.append(.init(path: id.rawValue, reason: refusal.reason))
                return
            case .success(let read):
                let reference = provider.apiKeyRef ?? GatewaySecrets.reference(for: id)
                provider.apiKeyRef = reference
                if let index = plan.keys.firstIndex(where: { $0.reference == reference }) {
                    if plan.keys[index].file == read.identity {
                        plan.keys[index].providers.append(id)
                    } else {
                        plan.conflicts.append(
                            "The gateway providers \(plan.keys[index].owners) and \(id.rawValue) name different key files "
                                + "for the reference \(reference)."
                        )
                    }
                } else {
                    plan.keys.append(Key(providers: [id], reference: reference, value: read.value, file: read.identity))
                }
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
        let problems = plan.configuration.problems.map(\.sentence) + plan.conflicts
        guard problems.isEmpty else {
            report.refused.append(.init(
                path: "gateway",
                reason: "nothing in it was written: " + problems.joined(separator: " ")
            ))
            return
        }
        var snapshot: [String: String?] = [:]
        for key in plan.keys {
            switch environment.secrets.lookup(key.reference) {
            case .found(let value): snapshot[key.reference] = .some(value)
            case .missing: snapshot[key.reference] = .some(nil)
            case .failed(let why):
                report.refused.append(.init(
                    path: "gateway",
                    reason: "nothing in it was written, because the keychain could not be read for \(key.reference): \(why)"
                ))
                return
            }
        }
        report.refused += plan.refused
        report.gateway += plan.lines
        var touched: [String] = []
        do {
            for key in plan.keys {
                if snapshot[key.reference] != .some(key.value) {
                    try environment.secrets.write(key.reference, key.value)
                    touched.append(key.reference)
                    report.gateway.append("Key of \(key.owners) stored (\(key.reference))")
                } else {
                    report.gatewayRemarks.append("Key of \(key.owners) unchanged (\(key.reference))")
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
            if configuration != original { try await environment.saveGateway(configuration, store) }
        } catch {
            var left: [String] = []
            for reference in touched.reversed() {
                do {
                    if case .some(.some(let previous)) = snapshot[reference] {
                        try environment.secrets.write(reference, previous)
                    } else {
                        try environment.secrets.delete(reference)
                    }
                } catch {
                    left.append(reference)
                }
            }
            throw WorkspaceSetupGatewayFailure(cause: error.readableMessage, notRestored: left.reversed())
        }
        let kept = Set(plan.configuration.providers.compactMap(\.apiKeyRef))
        let dropped = Set(original.providers.compactMap(\.apiKeyRef)).subtracting(kept)
        for reference in dropped.sorted() {
            report.gatewayRemarks.append("Nothing under \(reference) was deleted from the keychain")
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
            return .unread("Models of \(provider.id.rawValue) not read: " + summary(of: refusal))
        } catch {
            return .unread("Models of \(provider.id.rawValue) not read: the provider could not be reached")
        }
    }

    static func summary(of refusal: GatewayModelDiscoveryError) -> String {
        switch refusal {
        case .badAddress: "the base URL is not an address the gateway can call"
        case .refused(let status, _): "the provider answered \(status)"
        case .unreachable: "the provider could not be reached"
        case .unreadable: "the provider answered, but not with a list of models"
        }
    }
}

public struct WorkspaceSetupGatewayFailure: Error, Equatable, LocalizedError {
    public let cause: String
    public let notRestored: [String]

    public var errorDescription: String? {
        guard !notRestored.isEmpty else { return "The gateway was not written: \(cause). Every key it stored was put back." }
        return "The gateway was not written: \(cause). The keychain could not be put back for "
            + ProseList.joined(notRestored) + ", so check those references in Keychain Access."
    }
}
