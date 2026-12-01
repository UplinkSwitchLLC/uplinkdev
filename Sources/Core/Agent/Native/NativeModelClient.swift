import Foundation

public struct NativeModelFailure: Error, Sendable, Hashable, CustomStringConvertible {
    public static let upstreamHeader = "x-uplinkdev-upstream"

    public let status: Int
    public let message: String
    public let upstream: String?
    public let midAnswer: Bool

    public init(status: Int, message: String, upstream: String? = nil, midAnswer: Bool = false) {
        self.status = status
        self.message = message
        self.upstream = upstream.flatMap { $0.isEmpty ? nil : $0 }
        self.midAnswer = midAnswer
    }

    public var provider: String? {
        upstream.map { label in label.firstIndex(of: "/").map { String(label[..<$0]) } ?? label }
    }

    public var model: String? {
        guard let upstream, let slash = upstream.firstIndex(of: "/") else { return nil }
        let model = String(upstream[upstream.index(after: slash)...])
        return model.isEmpty ? nil : model
    }

    public var description: String {
        guard let provider else { return message }
        let model = model.map { " for \($0)" } ?? ""
        let said = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = midAnswer
            ? "The provider \(provider) stopped mid-answer\(model)"
            : "The provider \(provider) answered \(status)\(model)"
        return said.isEmpty ? lead + "." : lead + ": " + said
    }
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
            let data = (try? await response.collected(limit: Self.errorBodyLimit)) ?? Data()
            let error = AnthropicMessagesCodec.decodeError(status: response.status, body: data)
            throw NativeModelFailure(status: error.status, message: error.message, upstream: response.headers[NativeModelFailure.upstreamHeader])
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
            throw NativeModelFailure(
                status: failure.status, message: failure.message,
                upstream: response.headers[NativeModelFailure.upstreamHeader], midAnswer: true
            )
        }
        guard finished else {
            throw NativeModelFailure(status: 0, message: "The gateway closed the reply before the model finished it.")
        }
        return assembler.response()
    }
}
