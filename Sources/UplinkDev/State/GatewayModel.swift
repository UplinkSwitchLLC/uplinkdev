import Core
import Foundation
import Observation

@MainActor
@Observable
final class GatewayModel {
    static let shared = GatewayModel()

    enum Discovery: Equatable {
        case idle
        case asking
        case found(Int)
        case failed(String)
    }

    private(set) var configuration = GatewayConfiguration()
    private(set) var status = GatewayStatus()
    private(set) var isLoaded = false
    private(set) var saveFailure: String?
    private(set) var discovery: [GatewayProviderID: Discovery] = [:]
    private(set) var keyed: Set<GatewayProviderID> = []
    private(set) var spentToday = 0.0
    private(set) var revision = 0
    private(set) var activeWorkspaces: Set<WorkspaceID> = []
    private(set) var ownerToken = ""

    @ObservationIgnored private(set) var service: GatewayService?
    @ObservationIgnored private var store: Store?
    @ObservationIgnored private var watching: [Task<Void, Never>] = []
    @ObservationIgnored private var saving: Task<Void, Never>?

    func start(on store: Store) async {
        guard service == nil else { return }
        self.store = store
        await attach(await GatewayService.stored(in: store))
    }

    func attach(_ service: GatewayService) async {
        guard self.service == nil else { return }
        self.service = service
        configuration = service.configuration
        ownerToken = service.tokens.ownerToken
        keyed = Set(configuration.providers.filter { service.secrets.has($0.apiKeyRef) }.map(\.id))
        isLoaded = true
        await service.start()
        status = service.status
        await refreshSpend()
        watching.append(Task { [weak self] in
            for await status in service.statusUpdates() {
                self?.status = status
            }
        })
        watching.append(Task { [weak self] in
            for await _ in service.telemetry.updates() {
                try? await Task.sleep(for: .milliseconds(250))
                let active = Set(await service.telemetry.all().compactMap(\.caller.workspaceID))
                guard let self else { return }
                revision += 1
                if active != activeWorkspaces { activeWorkspaces = active }
                await refreshSpend()
            }
        })
        if let store {
            watching.append(Task {
                for await _ in store.changes(of: [.workspaces]) {
                    await service.tokens.revokeArchived(in: store)
                }
            })
        }
    }

    func stop() async {
        for task in watching { task.cancel() }
        watching = []
        let service = service
        self.service = nil
        service?.stop()
        status = GatewayStatus(preferredPort: configuration.port)
        await service?.spend.flush()
        await service?.routeHealth.flush()
    }

    func dismissSaveFailure() {
        saveFailure = nil
    }

    func change(_ edit: (inout GatewayConfiguration) -> Void) {
        guard isLoaded, let store, let service else { return }
        var next = configuration
        edit(&next)
        guard next != configuration else { return }
        configuration = next
        let pending = saving
        saving = Task {
            await pending?.value
            do {
                try await next.save(to: store)
                saveFailure = nil
            } catch {
                saveFailure = error.readableMessage
            }
            await service.apply(next)
        }
    }

    func save(_ provider: GatewayProvider, key: String?) {
        var provider = provider
        if let key, !key.isEmpty {
            let reference = provider.apiKeyRef ?? GatewaySecrets.reference(for: provider.id)
            do {
                try service?.secrets.write(reference, key)
                provider.apiKeyRef = reference
                keyed.insert(provider.id)
            } catch {
                saveFailure = error.readableMessage
            }
        }
        change { configuration in
            if let index = configuration.providers.firstIndex(where: { $0.id == provider.id }) {
                configuration.providers[index] = provider
            } else {
                configuration.providers.append(provider)
            }
        }
    }

    func delete(_ provider: GatewayProvider) {
        if let reference = provider.apiKeyRef { try? service?.secrets.delete(reference) }
        keyed.remove(provider.id)
        discovery[provider.id] = nil
        change { configuration in
            configuration.providers.removeAll { $0.id == provider.id }
        }
    }

    func forgetKey(of provider: GatewayProvider) {
        if let reference = provider.apiKeyRef { try? service?.secrets.delete(reference) }
        keyed.remove(provider.id)
    }

    func save(_ alias: GatewayModelAlias, replacing original: String?) {
        change { configuration in
            if let original, let index = configuration.aliases.firstIndex(where: { $0.alias == original }) {
                configuration.aliases[index] = alias
            } else {
                configuration.aliases.append(alias)
            }
        }
    }

    func delete(_ alias: GatewayModelAlias) {
        change { $0.aliases.removeAll { $0.alias == alias.alias } }
    }

    func testAndFetch(_ provider: GatewayProvider, key: String?) async -> Discovery {
        guard let service else { return .failed("The gateway is not running.") }
        discovery[provider.id] = .asking
        let secret = key.flatMap { $0.isEmpty ? nil : $0 } ?? provider.apiKeyRef.flatMap(service.secrets.read)
        let outcome: Discovery
        do {
            let names = try await GatewayModelDiscovery.fetch(provider, apiKey: secret, upstream: URLSessionUpstream())
            if configuration.provider(provider.id) != nil {
                change { configuration in
                    guard let index = configuration.providers.firstIndex(where: { $0.id == provider.id }) else { return }
                    configuration.providers[index].discovered = names
                }
            }
            outcome = .found(names.count)
            lastDiscovered[provider.id] = names
        } catch let refusal as GatewayModelDiscoveryError {
            outcome = .failed(refusal.readableMessage)
        } catch {
            outcome = .failed(error.readableMessage)
        }
        discovery[provider.id] = outcome
        return outcome
    }

    private(set) var lastDiscovered: [GatewayProviderID: [String]] = [:]

    func regenerateOwnerToken() {
        guard let service else { return }
        let fresh = GatewayTokens.mint()
        do {
            try service.secrets.write(GatewayTokens.ownerReference, fresh)
            service.tokens.replaceOwnerToken(fresh)
            ownerToken = fresh
        } catch {
            saveFailure = error.readableMessage
        }
    }

    func records(for workspace: WorkspaceID) async -> [GatewayRequestRecord] {
        await service?.telemetry.records(for: workspace) ?? []
    }

    func routeHealth() async -> [String: GatewayRouteStats] {
        await service?.routeHealth.snapshot() ?? [:]
    }

    func hasTraffic(for workspace: WorkspaceID) async -> Bool {
        await service?.telemetry.hasTraffic(for: workspace) ?? false
    }

    func clear(_ workspace: WorkspaceID) async {
        await service?.telemetry.clear(workspace: workspace)
    }

    #if DEBUG
    func seed(_ configuration: GatewayConfiguration, status: GatewayStatus, keyed: Set<GatewayProviderID>, spentToday: Double) {
        self.configuration = configuration
        self.status = status
        self.keyed = keyed
        self.spentToday = spentToday
        ownerToken = "udgw-0000000000000000000000000000000000000000000"
        isLoaded = true
    }
    #endif

    private func refreshSpend() async {
        guard let service else { return }
        let spent = await service.spend.snapshot().spent(on: GatewayBudgetLedger.day(of: Date()))
        if spent != spentToday { spentToday = spent }
    }
}
