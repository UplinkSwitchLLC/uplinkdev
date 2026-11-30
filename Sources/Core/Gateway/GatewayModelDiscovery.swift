import Foundation

public enum GatewayModelDiscoveryError: Error, Equatable, Sendable {
    case badAddress
    case refused(status: Int, message: String)
    case unreachable(String)
    case unreadable

    public var readableMessage: String {
        switch self {
        case .badAddress:
            "The base URL is not an address the gateway can call."
        case .refused(let status, let message):
            "The provider answered \(status): \(message)"
        case .unreachable(let reason):
            "The provider could not be reached: \(reason)"
        case .unreadable:
            "The provider answered, but not with a list of models."
        }
    }
}

public enum GatewayModelDiscovery {
    public static let notReached = "could not be reached"
    public static let timedOut = "did not answer in time"
    public static let endedEarly = "the connection ended early"
    public static let cancelled = "the request was cancelled"

    public static func publicReason(for error: any Error, otherwise fallback: String = notReached) -> String {
        if error is CancellationError { return cancelled }
        guard let failure = error as? URLError else { return fallback }
        switch failure.code {
        case .timedOut: return timedOut
        case .networkConnectionLost: return endedEarly
        case .cancelled: return cancelled
        default: return fallback
        }
    }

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
        let held = [apiKey].compactMap(\.self) + provider.headers.map(\.value)
        let response: GatewayUpstreamResponse
        do {
            response = try await upstream.send(GatewayUpstreamRequest(url: url, method: "GET", headers: headers, timeout: 30))
        } catch {
            throw GatewayModelDiscoveryError.unreachable(publicReason(for: error))
        }
        let status = response.status
        let raw: Data
        do {
            raw = try await response.collected(limit: 8 * 1024 * 1024)
        } catch {
            throw GatewayModelDiscoveryError.unreachable(publicReason(for: error, otherwise: endedEarly))
        }
        guard (200 ..< 300).contains(status) else {
            let cleaned = Data(GatewaySecretRedaction.redact(String(decoding: raw, as: UTF8.self), secrets: held).utf8)
            let failure = GatewayCodecs.upstream(provider.wire).decodeError(status: status, body: cleaned)
            throw GatewayModelDiscoveryError.refused(
                status: status, message: GatewaySecretRedaction.redact(failure.message, secrets: held)
            )
        }
        guard let body = GatewayJSON.parse(raw), let models = GatewayModelCatalogue.models(in: body, wire: provider.wire) else {
            throw GatewayModelDiscoveryError.unreadable
        }
        return models
    }
}
