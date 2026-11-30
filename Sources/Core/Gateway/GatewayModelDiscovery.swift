import Foundation

public enum GatewayModelDiscoveryError: Error, Equatable, Sendable {
    case badAddress
    case refused(status: Int, message: String)
    case unreadable

    public var readableMessage: String {
        switch self {
        case .badAddress:
            "The base URL is not an address the gateway can call."
        case .refused(let status, let message):
            "The provider answered \(status): \(message)"
        case .unreadable:
            "The provider answered, but not with a list of models."
        }
    }
}

public enum GatewayModelDiscovery {
    public static func names(in body: GatewayJSON, wire: GatewayWireProtocol) -> [String]? {
        GatewayModelCatalogue.models(in: body, wire: wire)?.map(\.model)
    }

    public static func fetch(
        _ provider: GatewayProvider,
        apiKey: String?,
        upstream: any GatewayUpstream
    ) async throws -> [GatewayDiscoveredModel] {
        guard let url = provider.modelsURL else { throw GatewayModelDiscoveryError.badAddress }
        var headers = provider.requestHeaders(apiKey: apiKey)
        headers["accept"] = "application/json"
        let response = try await upstream.send(GatewayUpstreamRequest(url: url, method: "GET", headers: headers, timeout: 30))
        let raw = try await response.collected(limit: 8 * 1024 * 1024)
        guard (200 ..< 300).contains(response.status) else {
            let failure = GatewayCodecs.upstream(provider.wire).decodeError(status: response.status, body: raw)
            let held = [apiKey].compactMap(\.self) + provider.headers.map(\.value)
            throw GatewayModelDiscoveryError.refused(
                status: response.status, message: GatewaySecretRedaction.redact(failure.message, secrets: held)
            )
        }
        guard let body = GatewayJSON.parse(raw), let models = GatewayModelCatalogue.models(in: body, wire: provider.wire) else {
            throw GatewayModelDiscoveryError.unreadable
        }
        return models
    }
}
