import Foundation
import Synchronization

public final class GatewayProfileBook: Sendable {
    public static let forgets: @Sendable (GatewayProfiles) async -> Void = { _ in }

    private let held: Mutex<GatewayProfiles>
    private let saving = Mutex<Task<Void, Never>?>(nil)
    private let persist: @Sendable (GatewayProfiles) async -> Void
    private let persistAfter: Duration
    private let changes = EventFanout<GatewayProfiles>()

    public init(
        _ profiles: GatewayProfiles = .init(),
        persistAfter: Duration = .seconds(2),
        persist: @escaping @Sendable (GatewayProfiles) async -> Void = GatewayProfileBook.forgets
    ) {
        held = Mutex(profiles)
        self.persistAfter = persistAfter
        self.persist = persist
    }

    public static func stored(in store: Store) async -> GatewayProfileBook {
        let profiles = GatewayProfiles.decode(try? await store.setting(GatewayProfiles.settingKey))
        return GatewayProfileBook(profiles) { profiles in
            try? await store.setSetting(GatewayProfiles.settingKey, profiles.encoded())
        }
    }

    public var snapshot: GatewayProfiles { held.withLock { $0 } }

    public func profile(_ key: GatewayProfileKey) -> GatewayModelProfile? {
        held.withLock { $0[key] }
    }

    public func updates() -> AsyncStream<GatewayProfiles> {
        changes.stream(bufferingPolicy: .bufferingNewest(1))
    }

    public func edit(_ key: GatewayProfileKey, _ change: (inout GatewayModelProfile) -> Void) {
        let next = held.withLock { profiles -> GatewayProfiles? in
            let before = profiles[key]
            profiles.edit(key, change)
            return profiles[key] == before ? nil : profiles
        }
        if let next { changed(next) }
    }

    public func record(_ status: GatewayCatalogueStatus) {
        let next = held.withLock { profiles in
            profiles.catalogues[status.provider] = status
            return profiles
        }
        changed(next)
    }

    public func forget(provider: GatewayProviderID) {
        let next = held.withLock { profiles in
            profiles.forget(provider: provider)
            return profiles
        }
        changed(next)
    }

    public func flush() async {
        let pending = saving.withLock { task -> Task<Void, Never>? in
            defer { task = nil }
            return task
        }
        guard let pending else { return }
        pending.cancel()
        await persist(snapshot)
    }

    private func changed(_ profiles: GatewayProfiles) {
        changes.yield(profiles)
        let delay = persistAfter
        saving.withLock { task in
            guard task == nil else { return }
            task = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                saving.withLock { $0 = nil }
                await persist(snapshot)
            }
        }
    }
}
