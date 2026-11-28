import Foundation

public struct NativeModelFailure: Error, Sendable, Hashable, CustomStringConvertible {
    public let status: Int
    public let message: String

    public init(status: Int, message: String) {
        self.status = status
        self.message = message
    }

    public var description: String { message }
}

public struct NativeModelClient: Sendable {
    public static let anthropicVersion = "2023-06-01"
    public static let errorBodyLimit = 256 * 1_024

    public let baseURL: String
    public let token: String
    public let upstream: any GatewayUpstream

    public init(baseURL: String, token: String, upstream: any GatewayUpstream) {
        self.baseURL = baseURL
        self.token = token
        self.upstream = upstream
    }

    public init(gateway: GatewayLaunch, upstream: any GatewayUpstream) {
        self.init(baseURL: gateway.environment.baseURL, token: gateway.environment.token, upstream: upstream)
    }

    public func request(for body: GatewayJSON) throws -> GatewayUpstreamRequest {
        let trimmed = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard let url = URL(string: trimmed + "/v1/messages") else {
            throw NativeModelFailure(status: 0, message: "The gateway address \(baseURL) is not a URL.")
        }
        return GatewayUpstreamRequest(
            url: url,
            headers: GatewayHTTPHeaders([
                "Content-Type": "application/json",
                "Accept": "text/event-stream",
                "Authorization": "Bearer \(token)",
                "anthropic-version": Self.anthropicVersion,
            ]),
            body: body.data
        )
    }

    public func stream(
        _ body: GatewayJSON,
        onEvent: @Sendable (GatewayStreamEvent) async -> Void
    ) async throws -> GatewayCanonicalResponse {
        let response = try await upstream.send(try request(for: body))
        guard (200 ..< 300).contains(response.status) else {
            let data = try await response.collected(limit: Self.errorBodyLimit)
            let error = AnthropicMessagesCodec.decodeError(status: response.status, body: data)
            throw NativeModelFailure(status: error.status, message: error.message)
        }
        var parser = ServerSentEventParser()
        var decoder = AnthropicMessagesCodec.makeStreamDecoder()
        var assembler = GatewayResponseAssembler(origin: .anthropicMessages)
        var finished = false
        do {
            for try await chunk in response.body {
                for event in parser.append(chunk) {
                    for decoded in decoder.decode(event) {
                        assembler.add(decoded)
                        if case .finish = decoded { finished = true }
                        await onEvent(decoded)
                    }
                }
                try Task.checkCancellation()
            }
            try Task.checkCancellation()
        } catch {
            response.cancel()
            throw error
        }
        for event in parser.finish() {
            for decoded in decoder.decode(event) {
                assembler.add(decoded)
                if case .finish = decoded { finished = true }
                await onEvent(decoded)
            }
        }
        for decoded in decoder.finish() { assembler.add(decoded) }
        if let failure = assembler.failure {
            throw NativeModelFailure(status: failure.status, message: failure.message)
        }
        guard finished else {
            throw NativeModelFailure(status: 0, message: "The gateway closed the reply before the model finished it.")
        }
        return assembler.response()
    }
}
