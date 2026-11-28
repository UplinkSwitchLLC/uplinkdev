import Foundation

public enum GatewayHTTPParseError: Error, Equatable, Sendable {
    case malformed
    case headTooLarge
    case bodyTooLarge

    public var status: Int {
        switch self {
        case .malformed: 400
        case .headTooLarge: 431
        case .bodyTooLarge: 413
        }
    }
}

public struct GatewayHTTPParser: Sendable {
    public static let maximumHeadBytes = 64 * 1024
    public static let maximumChunkLineBytes = 4 * 1024
    public static let defaultMaximumBodyBytes = 512 * 1024 * 1024

    private var buffer: [UInt8] = []
    private var pending: Head?
    private var continued = false
    private let maximumBodyBytes: Int

    struct Head: Sendable {
        var method: String
        var target: String
        var headers: GatewayHTTPHeaders
        var length: Int?
        var chunked: Bool
    }

    public init(maximumBodyBytes: Int = GatewayHTTPParser.defaultMaximumBodyBytes) {
        self.maximumBodyBytes = maximumBodyBytes
    }

    public mutating func append(_ data: Data) {
        buffer.append(contentsOf: data)
    }

    public var isIdle: Bool { buffer.isEmpty && pending == nil }

    public mutating func needsContinue() throws -> Bool {
        if pending == nil { try readHead() }
        guard let pending, !continued, pending.headers.contains("expect", token: "100-continue") else { return false }
        continued = true
        return true
    }

    public mutating func next() throws -> GatewayHTTPRequest? {
        if pending == nil { try readHead() }
        guard let head = pending else { return nil }
        let body: [UInt8]
        if head.chunked {
            guard let decoded = try readChunked() else { return nil }
            body = decoded
        } else {
            let length = head.length ?? 0
            guard buffer.count >= length else { return nil }
            body = Array(buffer.prefix(length))
            buffer.removeFirst(length)
        }
        pending = nil
        continued = false
        return GatewayHTTPRequest(method: head.method, target: head.target, headers: head.headers, body: Data(body))
    }

    private mutating func readHead() throws {
        guard let end = Self.find([13, 10, 13, 10], in: buffer, from: 0) else {
            if buffer.count > Self.maximumHeadBytes { throw GatewayHTTPParseError.headTooLarge }
            return
        }
        guard end <= Self.maximumHeadBytes else { throw GatewayHTTPParseError.headTooLarge }
        let text = String(decoding: buffer[0 ..< end], as: UTF8.self)
        buffer.removeFirst(end + 4)
        var lines = text.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { throw GatewayHTTPParseError.malformed }
        var headers = GatewayHTTPHeaders()
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw GatewayHTTPParseError.malformed }
            let name = String(line[..<colon])
            guard !name.isEmpty, !name.contains(" ") else { throw GatewayHTTPParseError.malformed }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers.fields.append(.init(name, value))
        }
        let chunked = headers.contains("transfer-encoding", token: "chunked")
        var length: Int?
        if headers["transfer-encoding"] != nil {
            guard chunked, headers["content-length"] == nil else { throw GatewayHTTPParseError.malformed }
        }
        if headers.fields.count(where: { $0.name.lowercased() == "content-length" }) > 1 {
            throw GatewayHTTPParseError.malformed
        }
        if let raw = headers["content-length"] {
            guard let parsed = Int(raw), parsed >= 0 else { throw GatewayHTTPParseError.malformed }
            guard parsed <= maximumBodyBytes else { throw GatewayHTTPParseError.bodyTooLarge }
            length = parsed
        }
        pending = Head(method: String(start[0]).uppercased(), target: String(start[1]), headers: headers, length: length, chunked: chunked)
    }

    private mutating func readChunked() throws -> [UInt8]? {
        var cursor = 0
        var body: [UInt8] = []
        while true {
            guard let lineEnd = Self.find([13, 10], in: buffer, from: cursor) else {
                if buffer.count - cursor > Self.maximumChunkLineBytes { throw GatewayHTTPParseError.malformed }
                return nil
            }
            let sizeText = String(decoding: buffer[cursor ..< lineEnd], as: UTF8.self)
                .split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let size = Int(sizeText, radix: 16), size >= 0 else { throw GatewayHTTPParseError.malformed }
            cursor = lineEnd + 2
            if size == 0 {
                let trailersStart = cursor
                while true {
                    guard buffer.count - trailersStart <= Self.maximumHeadBytes else {
                        throw GatewayHTTPParseError.headTooLarge
                    }
                    guard let trailerEnd = Self.find([13, 10], in: buffer, from: cursor) else { return nil }
                    let empty = trailerEnd == cursor
                    cursor = trailerEnd + 2
                    if empty { break }
                }
                buffer.removeFirst(cursor)
                return body
            }
            guard body.count + size <= maximumBodyBytes else { throw GatewayHTTPParseError.bodyTooLarge }
            guard buffer.count >= cursor + size + 2 else { return nil }
            body.append(contentsOf: buffer[cursor ..< cursor + size])
            cursor += size
            guard buffer[cursor] == 13, buffer[cursor + 1] == 10 else { throw GatewayHTTPParseError.malformed }
            cursor += 2
        }
    }

    static func find(_ needle: [UInt8], in haystack: [UInt8], from start: Int) -> Int? {
        guard haystack.count >= needle.count, start <= haystack.count - needle.count else { return nil }
        var index = start
        let last = haystack.count - needle.count
        while index <= last {
            if haystack[index] == needle[0], Array(haystack[index ..< index + needle.count]) == needle { return index }
            index += 1
        }
        return nil
    }
}
