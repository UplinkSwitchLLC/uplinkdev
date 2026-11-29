import Foundation

extension GatewayService {
    public func apiKey(for provider: GatewayProvider) -> String? {
        guard let reference = provider.apiKeyRef, !reference.isEmpty else { return nil }
        if let held = keys.withLock({ $0[reference] }) { return held }
        guard let read = secrets.read(reference) else { return nil }
        keys.withLock { $0[reference] = read }
        return read
    }

    public func forgetKeys() {
        keys.withLock { $0.removeAll() }
    }

    public func discover(_ provider: GatewayProvider, apiKey given: String? = nil) async throws -> [GatewayDiscoveredModel] {
        let secret = given.flatMap { $0.isEmpty ? nil : $0 } ?? apiKey(for: provider)
        let records = configuration.provider(provider.id) != nil
        do {
            let models = try await GatewayModelDiscovery.fetch(provider, apiKey: secret, upstream: upstream)
            if records {
                let date = now()
                for model in models {
                    profiles.edit(GatewayProfileKey(provider: provider.id, model: model.model)) { profile in
                        GatewayModelCatalogue.apply(model, to: &profile, wire: provider.wire, at: date)
                    }
                }
                profiles.record(GatewayCatalogueStatus(provider: provider.id, fetchedAt: date, count: models.count))
            }
            return models
        } catch {
            if records {
                let message = (error as? GatewayModelDiscoveryError)?.readableMessage ?? error.readableMessage
                profiles.record(GatewayCatalogueStatus(
                    provider: provider.id, fetchedAt: now(), count: provider.discovered.count, failure: message
                ))
            }
            throw error
        }
    }

    public func probe(_ provider: GatewayProvider, model: String) async -> GatewayProbeReport {
        let key = GatewayProfileKey(provider: provider.id, model: model)
        profiles.edit(key) { GatewayModelCatalogue.fillFromTables(&$0, at: now()) }
        let report = await GatewayModelProbe(
            provider: provider, model: model, apiKey: apiKey(for: provider), upstream: upstream, book: profiles, now: now
        ).run()
        if let calls = profiles.profile(key)?.toolCalls, calls.source == .probed, calls.value == .text {
            _ = await routeHealth.markWritesToolCallsAsText(key.label)
        }
        return report
    }

    func probeOnFirstUse(_ target: GatewayResolvedTarget) {
        guard probesOnFirstUse, target.profile?.probedAt == nil else { return }
        let key = target.key
        guard probing.withLock({ $0.insert(key).inserted }) else { return }
        Task.detached(priority: .background) { [weak self] in
            guard let self else { return }
            _ = await probe(target.provider, model: target.model)
            _ = probing.withLock { $0.remove(key) }
        }
    }

    func learn(_ key: GatewayProfileKey, _ change: (inout GatewayModelProfile, Date) -> Void) {
        let date = now()
        profiles.edit(key) { change(&$0, date) }
    }

    func noteRateLimits(_ headers: GatewayHTTPHeaders, for target: GatewayResolvedTarget) {
        let names = GatewayRateLimitHeaders.names(in: headers)
        guard !names.isEmpty else { return }
        let held = Set(target.profile?.rateLimitHeaders?.value ?? [])
        guard !held.isSuperset(of: names) else { return }
        learn(target.key) { profile, date in
            let merged = Array(Set(names).union(profile.rateLimitHeaders?.value ?? [])).sorted()
            profile.set(\.rateLimitHeaders, merged, from: .learned, at: date)
        }
    }

    static func rateLimitHeaders(from upstream: GatewayHTTPHeaders, into headers: inout GatewayHTTPHeaders) {
        for field in upstream.fields where GatewayRateLimitHeaders.isRateLimit(field.name) {
            headers[field.name] = field.value
        }
    }
}
