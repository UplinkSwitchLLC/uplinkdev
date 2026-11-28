import Foundation

public struct GatewayHTTPHeaders: Sendable, Equatable {
    public struct Field: Sendable, Equatable {
        public var name: String
        public var value: String

        public init(_ name: String, _ value: String) {
            self.name = name
            self.value = value
        }
    }

    public var fields: [Field]

    public init(_ fields: [Field] = []) {
        self.fields = fields
    }

    public init(_ pairs: KeyValuePairs<String, String>) {
        self.fields = pairs.map { Field($0.key, $0.value) }
    }

    public subscript(name: String) -> String? {
        get {
            let wanted = name.lowercased()
            return fields.first { $0.name.lowercased() == wanted }?.value
        }
        set {
            let wanted = name.lowercased()
            fields.removeAll { $0.name.lowercased() == wanted }
            if let newValue { fields.append(Field(name, newValue)) }
        }
    }

    public func contains(_ name: String, token: String) -> Bool {
        guard let value = self[name] else { return false }
        return value.lowercased().split(separator: ",").contains {
            $0.trimmingCharacters(in: .whitespaces) == token
        }
    }
}

public struct GatewayHTTPRequest: Sendable, Equatable {
    public var method: String
    public var target: String
    public var headers: GatewayHTTPHeaders
    public var body: Data

    public init(method: String, target: String, headers: GatewayHTTPHeaders = .init(), body: Data = Data()) {
        self.method = method
        self.target = target
        self.headers = headers
        self.body = body
    }

    public var path: String {
        let raw = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        return raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    }

    public var query: [String: String] {
        guard let raw = target.split(separator: "?", maxSplits: 1).dropFirst().first else { return [:] }
        var out: [String: String] = [:]
        for pair in raw.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first.flatMap({ String($0).removingPercentEncoding }) else { continue }
            out[key] = parts.count > 1 ? String(parts[1]).removingPercentEncoding ?? "" : ""
        }
        return out
    }

    public var bearerToken: String? {
        if let authorisation = headers["authorization"] {
            let parts = authorisation.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "bearer" {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        if let key = headers["x-api-key"], !key.isEmpty { return key }
        if let key = headers["x-goog-api-key"], !key.isEmpty { return key }
        return nil
    }

    public var wantsClose: Bool {
        headers.contains("connection", token: "close")
    }
}

public struct GatewayHTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: GatewayHTTPHeaders
    public var body: Data

    public init(status: Int, headers: GatewayHTTPHeaders = .init(), body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(_ status: Int, _ value: GatewayJSON, headers: GatewayHTTPHeaders = .init()) -> GatewayHTTPResponse {
        var headers = headers
        headers["content-type"] = "application/json"
        return GatewayHTTPResponse(status: status, headers: headers, body: value.data)
    }

    public static func reason(for status: Int) -> String {
        switch status {
        case 100: "Continue"
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 402: "Payment Required"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 408: "Request Timeout"
        case 413: "Content Too Large"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 502: "Bad Gateway"
        case 503: "Service Unavailable"
        case 504: "Gateway Timeout"
        case 529: "Overloaded"
        default: status < 400 ? "OK" : "Error"
        }
    }

    public static func head(status: Int, headers: GatewayHTTPHeaders) -> Data {
        var text = "HTTP/1.1 \(status) \(reason(for: status))\r\n"
        for field in headers.fields {
            let name = field.name.filter { !$0.isNewline }
            let value = field.value.filter { !$0.isNewline }
            text += "\(name): \(value)\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }

    public func encoded(keepAlive: Bool) -> Data {
        var headers = headers
        headers["transfer-encoding"] = nil
        headers["content-length"] = String(body.count)
        headers["connection"] = keepAlive ? "keep-alive" : "close"
        return Self.head(status: status, headers: headers) + body
    }

    public static func streamHead(status: Int, headers: GatewayHTTPHeaders, keepAlive: Bool) -> Data {
        var headers = headers
        headers["content-length"] = nil
        headers["transfer-encoding"] = "chunked"
        headers["connection"] = keepAlive ? "keep-alive" : "close"
        return head(status: status, headers: headers)
    }

    public static func chunk(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        return Data((String(data.count, radix: 16) + "\r\n").utf8) + data + Data("\r\n".utf8)
    }

    public static let lastChunk = Data("0\r\n\r\n".utf8)
}
