import Foundation

public struct GatewayUpstreamRefusal: Sendable {
    public enum Source: Sendable, Hashable {
        case status(Int)
        case body
        case frame(event: String?)
    }

    public static let messageLimit = 2_000

    public let failure: GatewayUpstreamError
    public let source: Source?
    public let body: Data?
    public let isJSON: Bool
    public let event: String?
    public let retryAfter: TimeInterval?
    public let headers: GatewayHTTPHeaders

    public var reached: Bool { body != nil }

    public var forwardableBody: Data? {
        guard case .status = source, isJSON else { return nil }
        return body
    }
    public var accepted: Bool { false }

    public var frame: Data {
        ServerSentEvent(event: event, data: String(decoding: body ?? Data(), as: UTF8.self)).encoded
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
        let event: String? = if case .frame(let name) = source { name } else { nil }
        let parsed = GatewayJSON.parse(payload)
        let sanitised: Data
        let text: String
        if let parsed {
            let clean = redactingStrings(parsed, secrets: secrets)
            sanitised = clean.data
            text = clean.text
        } else {
            text = GatewaySecretRedaction.redact(String(decoding: payload, as: UTF8.self), secrets: secrets)
            sanitised = Data(text.utf8)
        }
        let decoded = GatewayCodecs.upstream(wire).decodeError(status: status ?? 0, body: sanitised)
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
            status: status ?? derivedStatus(parsed, kind: kind, envelope: envelope || source != .body),
            kind: kind,
            message: String(message.prefix(messageLimit))
        )
        return GatewayUpstreamRefusal(
            failure: failure, source: source, body: sanitised, isJSON: parsed != nil, event: event,
            retryAfter: GatewayRouteHealth.retryAfter(headers, now: now), headers: headers
        )
    }

    public static func unreached(status: Int, kind: String, message: String, secrets: [String]) -> GatewayUpstreamRefusal {
        GatewayUpstreamRefusal(
            failure: GatewayUpstreamError(
                status: status, kind: kind,
                message: String(GatewaySecretRedaction.redact(message, secrets: secrets).prefix(messageLimit))
            ),
            source: nil, body: nil, isJSON: false, event: nil, retryAfter: nil, headers: GatewayHTTPHeaders()
        )
    }

    public static func isErrorEnvelope(_ json: GatewayJSON) -> Bool {
        let object = json.items?.first ?? json
        if object["type"]?.string == "error" { return true }
        guard let error = object["error"] else { return false }
        return !error.isNull
    }

    public static func isFailure(_ event: ServerSentEvent, decoded: [GatewayStreamEvent]) -> Bool {
        event.event == "error" || decoded.contains { if case .failure = $0 { true } else { false } }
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
        case .number, .bool, .null: json
        }
    }
}
