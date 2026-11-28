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
        let rows = body["data"]?.items ?? body["models"]?.items ?? body.items
        guard let rows else { return nil }
        var seen = Set<String>()
        var out: [String] = []
        for row in rows {
            guard var name = row["id"]?.string ?? row["name"]?.string ?? row.string else { continue }
            if wire == .gemini, name.hasPrefix("models/") { name.removeFirst("models/".count) }
            if !name.isEmpty, seen.insert(name).inserted { out.append(name) }
        }
        return out
    }

    public static func fetch(
        _ provider: GatewayProvider,
        apiKey: String?,
        upstream: any GatewayUpstream
    ) async throws -> [String] {
        guard let url = provider.modelsURL else { throw GatewayModelDiscoveryError.badAddress }
        var headers = provider.requestHeaders(apiKey: apiKey)
        headers["accept"] = "application/json"
        let response = try await upstream.send(GatewayUpstreamRequest(url: url, method: "GET", headers: headers, timeout: 30))
        let raw = try await response.collected(limit: 8 * 1024 * 1024)
        guard (200 ..< 300).contains(response.status) else {
            let failure = GatewayCodecs.upstream(provider.wire).decodeError(status: response.status, body: raw)
            throw GatewayModelDiscoveryError.refused(status: response.status, message: failure.message)
        }
        guard let body = GatewayJSON.parse(raw), let names = names(in: body, wire: provider.wire) else {
            throw GatewayModelDiscoveryError.unreadable
        }
        return names
    }
}
