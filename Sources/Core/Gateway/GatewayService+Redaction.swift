import Foundation

extension GatewayService {
    func credentials(of provider: GatewayProvider) -> [String] {
        [apiKey(for: provider)].compactMap(\.self) + provider.headers.map(\.value)
    }

    func redacting(_ text: String, for provider: GatewayProvider) -> String {
        GatewaySecretRedaction.redact(text, secrets: credentials(of: provider))
    }

    func redacting(_ body: Data, for provider: GatewayProvider) -> Data {
        GatewaySecretRedaction.redact(body, secrets: credentials(of: provider))
    }

    func redacting(_ failure: GatewayUpstreamError, for provider: GatewayProvider) -> GatewayUpstreamError {
        GatewayUpstreamError(status: failure.status, kind: failure.kind, message: redacting(failure.message, for: provider))
    }
}
