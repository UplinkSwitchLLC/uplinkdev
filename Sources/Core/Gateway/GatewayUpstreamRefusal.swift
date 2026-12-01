import Foundation

public struct GatewayUpstreamRefusal: Sendable {
    public enum Source: Sendable, Hashable {
        case status(Int)
        case body
        case frame(event: String?)
    }

    public static let messageLimit = 2_000
    public static let unreadableMessage = "The provider refused the request with an error the gateway could not read."

    public let failure: GatewayUpstreamError
    public let source: Source?
    public let body: Data?
    public let isJSON: Bool
    public let retryAfter: TimeInterval?
    public let rateLimits: GatewayHTTPHeaders

    public var reached: Bool { body != nil }

    public var forwardableBody: Data? {
        guard case .status = source, isJSON else { return nil }
        return body
    }
    public var accepted: Bool { false }

    public var event: GatewayStreamEvent {
        .failure(status: failure.status, kind: failure.kind, message: failure.message)
    }

    public static func answered(
        _ payload: Data,
        from source: Source,
        headers: GatewayHTTPHeaders,
        wire: GatewayWireProtocol,
        secrets: [String],
        now: Date = Date()
    ) -> GatewayUpstreamRefusal {
        let status: Int? = if case .status(let code) = source { code } else { nil }
        let parsed = GatewayJSON.parse(payload)
        let sanitised: Data
        let text: String
        let looksStructured = String(decoding: payload.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).first.map { $0 == "{" || $0 == "[" } ?? false
        if let parsed {
            let clean = redactingStrings(parsed, secrets: secrets)
            sanitised = clean.data
            text = clean.text
        } else if looksStructured {
            let generic = GatewayUpstreamError(status: status ?? 502, kind: "api_error", message: unreadableMessage)
            let envelope = GatewayCodecs.client(wire)?.encodeError(generic)
                ?? .fields(["error": .fields(["code": .integer(generic.status), "message": .string(unreadableMessage)])])
            sanitised = envelope.data
            text = unreadableMessage
        } else {
            text = GatewaySecretRedaction.redact(String(decoding: payload, as: UTF8.self), secrets: secrets)
            sanitised = Data(text.utf8)
        }
        let fromFrame: GatewayUpstreamError? = if case .frame(let name) = source {
            protocolFailure(ServerSentEvent(event: name, data: text), wire: wire)
        } else {
            nil
        }
        let decoded = fromFrame ?? GatewayCodecs.upstream(wire).decodeError(status: status ?? 0, body: sanitised)
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var message = decoded.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty || message.hasPrefix("The upstream answered with status") { message = shown }
        if message.isEmpty { message = "The provider refused the request and said nothing more." }
        let envelope = parsed.map(isErrorEnvelope) ?? false
        if source == .body, !envelope {
            message = "The provider answered with something that is not a \(wire.label) response: " + message
        }
        let kind = decoded.kind.isEmpty ? "api_error" : decoded.kind
        let failure = GatewayUpstreamError(
            status: status ?? fromFrame?.status ?? derivedStatus(parsed, kind: kind, envelope: envelope || source != .body),
            kind: kind,
            message: String(message.prefix(messageLimit))
        )
        let validated = GatewayRateLimitHeaders.validated(headers, secrets: secrets)
        let kept: Source = if case .frame(let name) = source { .frame(event: terminalName(name, wire: wire)) } else { source }
        return GatewayUpstreamRefusal(
            failure: failure, source: kept, body: sanitised, isJSON: parsed != nil || looksStructured,
            retryAfter: GatewayRouteHealth.retryAfter(validated, now: now),
            rateLimits: validated
        )
    }

    public static func unreached(status: Int, kind: String, message: String, secrets: [String]) -> GatewayUpstreamRefusal {
        GatewayUpstreamRefusal(
            failure: GatewayUpstreamError(
                status: status, kind: kind,
                message: String(GatewaySecretRedaction.redact(message, secrets: secrets).prefix(messageLimit))
            ),
            source: nil, body: nil, isJSON: false, retryAfter: nil, rateLimits: GatewayHTTPHeaders()
        )
    }

    public static func terminalNames(_ wire: GatewayWireProtocol) -> Set<String> {
        switch wire {
        case .anthropicMessages: ["error"]
        case .openAIResponses: ["error", "response.failed"]
        case .openAIChat, .gemini: []
        }
    }

    public static func errorName(_ wire: GatewayWireProtocol) -> String? {
        switch wire {
        case .anthropicMessages, .openAIResponses: "error"
        case .openAIChat, .gemini: nil
        }
    }

    public static func terminalName(_ name: String?, wire: GatewayWireProtocol) -> String? {
        guard let name, terminalNames(wire).contains(name) else { return errorName(wire) }
        return name
    }

    public var sameWireFrame: Data {
        let name: String? = if case .frame(let kept)? = source { kept } else { nil }
        return ServerSentEvent(event: name, data: String(decoding: body ?? Data(), as: UTF8.self)).encoded
    }

    public static func isErrorEnvelope(_ json: GatewayJSON) -> Bool {
        let object = json.items?.first ?? json
        if object["type"]?.string == "error" { return true }
        guard let error = object["error"] else { return false }
        return !error.isNull
    }

    public static func isFailure(_ frame: SSEFrame, decoded: [GatewayStreamEvent]) -> Bool {
        frame.name == "error" || decoded.contains { if case .failure = $0 { true } else { false } }
    }

    static func protocolFailure(_ event: ServerSentEvent, wire: GatewayWireProtocol) -> GatewayUpstreamError? {
        var decoder = GatewayCodecs.upstream(wire).makeStreamDecoder()
        for decoded in decoder.decode(event) {
            if case .failure(let status, let kind, let message) = decoded {
                return GatewayUpstreamError(status: status, kind: kind, message: message)
            }
        }
        return nil
    }

    static func derivedStatus(_ json: GatewayJSON?, kind: String, envelope: Bool) -> Int {
        guard envelope else { return 502 }
        let object = json?.items?.first ?? json
        if let code = object?["error"]?["code"]?.int ?? object?["code"]?.int, (400 ... 599).contains(code) { return code }
        return AnthropicMessagesCodec.status(forErrorKind: kind)
    }

    static func redactingStrings(_ json: GatewayJSON, secrets: [String]) -> GatewayJSON {
        switch json {
        case .string(let text): .string(GatewaySecretRedaction.redact(text, secrets: secrets))
        case .array(let items): .array(items.map { redactingStrings($0, secrets: secrets) })
        case .object(let fields):
            .object(fields.map {
                GatewayJSONField(GatewaySecretRedaction.redact($0.key, secrets: secrets), redactingStrings($0.value, secrets: secrets))
            })
        case .number(let literal):
            secrets.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == literal } ? .string(GatewaySecretRedaction.mark) : json
        case .bool, .null: json
        }
    }
}
