import Foundation

public struct GatewayEncodedRequest: Sendable, Hashable {
    public var body: GatewayJSON
    public var notes: [String]

    public init(body: GatewayJSON, notes: [String] = []) {
        self.body = body
        self.notes = notes
    }
}

public protocol GatewayUpstreamCodec {
    static var wire: GatewayWireProtocol { get }
    static func encodeRequest(_ request: GatewayCanonicalRequest, definition: GatewayModelDefinition?) -> GatewayEncodedRequest
    static func decodeResponse(_ body: GatewayJSON) throws -> GatewayCanonicalResponse
    static func makeStreamDecoder() -> any GatewayStreamDecoder
    static func decodeError(status: Int, body: Data) -> GatewayUpstreamError
}

public protocol GatewayClientCodec: GatewayUpstreamCodec {
    static func decodeRequest(_ body: GatewayJSON) throws -> GatewayCanonicalRequest
    static func encodeResponse(_ response: GatewayCanonicalResponse, request: GatewayCanonicalRequest) -> GatewayJSON
    static func makeStreamEncoder(request: GatewayCanonicalRequest) -> any GatewayStreamEncoder
    static func makeStreamEncoder(request: GatewayCanonicalRequest, origin: GatewayWireProtocol) -> any GatewayStreamEncoder
    static func encodeError(_ error: GatewayUpstreamError) -> GatewayJSON
}

public enum GatewaySignature {
    static let marker = "udgw:"

    public static func wrap(_ signature: String?, origin: GatewayWireProtocol, for wire: GatewayWireProtocol) -> String {
        guard origin != wire else { return signature ?? "" }
        return marker + origin.rawValue + ":" + (signature ?? "")
    }

    public static func unwrap(_ signature: String?, receivedOn wire: GatewayWireProtocol) -> (signature: String?, origin: GatewayWireProtocol) {
        guard let signature, signature.hasPrefix(marker) else { return (signature, wire) }
        let rest = signature.dropFirst(marker.count)
        guard let colon = rest.firstIndex(of: ":"),
              let origin = GatewayWireProtocol(rawValue: String(rest[..<colon])) else { return (signature, wire) }
        let inner = String(rest[rest.index(after: colon)...])
        return (inner.isEmpty ? nil : inner, origin)
    }
}

extension GatewayCanonicalRequest {
    public func strippingCacheControl() -> GatewayCanonicalRequest {
        var copy = self
        copy.system = system.map(Self.stripped)
        copy.messages = messages.map { GatewayMessage(role: $0.role, parts: $0.parts.map(Self.stripped)) }
        copy.tools = tools.map { tool in
            var tool = tool
            tool.cache = nil
            return tool
        }
        return copy
    }

    private static func stripped(_ part: GatewayPart) -> GatewayPart {
        switch part {
        case .text(let text, _):
            .text(text)
        case .image(let source, _):
            .image(source)
        case .toolCall(let id, let name, let arguments, let kind, _):
            .toolCall(id: id, name: name, arguments: arguments, kind: kind)
        case .toolResult(let id, let content, let isError, let kind, _):
            .toolResult(id: id, content: content.map(stripped), isError: isError, kind: kind)
        case .thinking, .redactedThinking, .opaque:
            part
        }
    }
}
